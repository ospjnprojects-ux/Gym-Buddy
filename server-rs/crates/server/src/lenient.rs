//! Lenient request-header bytes, like the Python server's HTTP parser (h11): control characters inside a
//! header VALUE (e.g. `X-GymBuddy-Device-Name: Head\x01er`) are accepted there, while hyper refuses the whole
//! request with an empty 400. This reader drops such bytes ONLY inside a request's header section (the handlers
//! remove control characters from those values anyway); bodies pass through untouched: after the headers it
//! skips exactly `Content-Length` bytes, and a chunked request turns the filter off for the rest of the
//! connection (never risks touching body bytes).
use std::io;
use std::pin::Pin;
use std::task::{Context, Poll};
use tokio::io::{AsyncRead, AsyncWrite, ReadBuf};

const HDR_KEEP: usize = 64 * 1024;

enum Mode {
    Header,
    Body(u64),
    /// chunked body: reading a chunk-size line (hex digits so far, inside extension?)
    ChunkLine(u64, bool),
    /// chunk data left, then its CRLF (2 bytes)
    ChunkData(u64),
    /// trailer section after the last chunk: bytes of the current line
    Trailer(u32),
    Passthrough,
}

pub struct LenientIo<T> {
    inner: T,
    mode: Mode,
    hdr: Vec<u8>,
    hdr_overflow: bool,
    end_match: u8,
}

impl<T> LenientIo<T> {
    pub fn new(inner: T) -> Self {
        LenientIo {
            inner,
            mode: Mode::Header,
            hdr: Vec::with_capacity(512),
            hdr_overflow: false,
            end_match: 0,
        }
    }

    fn header_done(&mut self) {
        let mut next = Mode::Header;
        if self.hdr_overflow {
            next = Mode::Passthrough;
        } else {
            let text = String::from_utf8_lossy(&self.hdr).to_ascii_lowercase();
            for line in text.split("\r\n").skip(1) {
                if let Some((k, v)) = line.split_once(':') {
                    let (k, v) = (k.trim(), v.trim());
                    if k == "transfer-encoding" && v.contains("chunked") {
                        next = Mode::ChunkLine(0, false);
                        break;
                    }
                    if k == "content-length" {
                        match v.parse::<u64>() {
                            Ok(n) if n > 0 => next = Mode::Body(n),
                            Ok(_) => {}
                            Err(_) => {
                                next = Mode::Passthrough;
                                break;
                            }
                        }
                    }
                }
            }
        }
        self.mode = next;
        self.hdr.clear();
        self.hdr_overflow = false;
        self.end_match = 0;
    }

    /// Filter `data` in place; returns the new length.
    fn filter(&mut self, data: &mut [u8]) -> usize {
        let mut w = 0;
        for r in 0..data.len() {
            let b = data[r];
            match self.mode {
                Mode::Passthrough => {
                    data[w] = b;
                    w += 1;
                }
                Mode::ChunkLine(acc, ext) => {
                    data[w] = b;
                    w += 1;
                    self.mode = match b {
                        b'\n' => {
                            if acc == 0 {
                                Mode::Trailer(0)
                            } else {
                                Mode::ChunkData(acc + 2)
                            }
                        }
                        b'\r' => Mode::ChunkLine(acc, true),
                        _ if ext => Mode::ChunkLine(acc, true),
                        b';' | b' ' | b'\t' => Mode::ChunkLine(acc, true),
                        _ => match (b as char).to_digit(16) {
                            Some(d) if acc < (1u64 << 56) => {
                                Mode::ChunkLine(acc * 16 + d as u64, false)
                            }
                            _ => Mode::Passthrough,
                        },
                    };
                }
                Mode::ChunkData(n) => {
                    data[w] = b;
                    w += 1;
                    self.mode = if n <= 1 {
                        Mode::ChunkLine(0, false)
                    } else {
                        Mode::ChunkData(n - 1)
                    };
                }
                Mode::Trailer(len) => {
                    data[w] = b;
                    w += 1;
                    self.mode = match b {
                        b'\n' if len == 0 => Mode::Header,
                        b'\n' => Mode::Trailer(0),
                        b'\r' => Mode::Trailer(len),
                        _ => Mode::Trailer(len + 1),
                    };
                }
                Mode::Body(n) => {
                    data[w] = b;
                    w += 1;
                    self.mode = if n <= 1 {
                        Mode::Header
                    } else {
                        Mode::Body(n - 1)
                    };
                }
                Mode::Header => {
                    let ctl = (b < 0x20 && b != b'\t' && b != b'\r' && b != b'\n') || b == 0x7f;
                    if ctl {
                        continue;
                    }
                    data[w] = b;
                    w += 1;
                    if self.hdr.len() < HDR_KEEP {
                        self.hdr.push(b);
                    } else {
                        self.hdr_overflow = true;
                    }
                    let want = b"\r\n\r\n"[self.end_match as usize];
                    if b == want {
                        self.end_match += 1;
                    } else {
                        self.end_match = if b == b'\r' { 1 } else { 0 };
                    }
                    if self.end_match == 4 {
                        // a request line may be preceded by empty lines: only a real header block counts
                        let only_crlf = self.hdr.iter().all(|c| *c == b'\r' || *c == b'\n');
                        if only_crlf {
                            self.hdr.clear();
                            self.end_match = 0;
                        } else {
                            self.header_done();
                        }
                    }
                }
            }
        }
        w
    }
}

impl<T: AsyncRead + Unpin> AsyncRead for LenientIo<T> {
    fn poll_read(
        self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &mut ReadBuf<'_>,
    ) -> Poll<io::Result<()>> {
        let this = self.get_mut();
        loop {
            let start = buf.filled().len();
            match Pin::new(&mut this.inner).poll_read(cx, buf) {
                Poll::Ready(Ok(())) => {
                    let end = buf.filled().len();
                    if end == start {
                        return Poll::Ready(Ok(())); // EOF
                    }
                    if matches!(this.mode, Mode::Passthrough) {
                        return Poll::Ready(Ok(()));
                    }
                    let mut tmp = buf.filled()[start..end].to_vec();
                    let n = this.filter(&mut tmp);
                    buf.filled_mut()[start..start + n].copy_from_slice(&tmp[..n]);
                    buf.set_filled(start + n);
                    if n > 0 {
                        return Poll::Ready(Ok(()));
                    }
                    // everything was filtered out: read again (an empty read would look like EOF)
                }
                other => return other,
            }
        }
    }
}

impl<T: AsyncWrite + Unpin> AsyncWrite for LenientIo<T> {
    fn poll_write(
        self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        data: &[u8],
    ) -> Poll<io::Result<usize>> {
        Pin::new(&mut self.get_mut().inner).poll_write(cx, data)
    }
    fn poll_flush(self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        Pin::new(&mut self.get_mut().inner).poll_flush(cx)
    }
    fn poll_shutdown(self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        Pin::new(&mut self.get_mut().inner).poll_shutdown(cx)
    }
    fn poll_write_vectored(
        self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        bufs: &[io::IoSlice<'_>],
    ) -> Poll<io::Result<usize>> {
        Pin::new(&mut self.get_mut().inner).poll_write_vectored(cx, bufs)
    }
    fn is_write_vectored(&self) -> bool {
        self.inner.is_write_vectored()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn filters_only_headers() {
        let mut l = LenientIo::new(());
        let mut c = b"POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n3;x\r\n\x01\x02\x03\r\n0\r\n\r\nGET / HTTP/1.1\r\nY: \x01\r\n\r\n".to_vec();
        let n = l.filter(&mut c);
        assert_eq!(&c[..n], b"POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n3;x\r\n\x01\x02\x03\r\n0\r\n\r\nGET / HTTP/1.1\r\nY: \r\n\r\n");
        let mut d = b"POST / HTTP/1.1\r\nX: a\x01b\r\nContent-Length: 3\r\n\r\n\x01\x02\x03GET / HTTP/1.1\r\nY: \x01\r\n\r\n".to_vec();
        let n = l.filter(&mut d);
        assert_eq!(&d[..n], b"POST / HTTP/1.1\r\nX: ab\r\nContent-Length: 3\r\n\r\n\x01\x02\x03GET / HTTP/1.1\r\nY: \r\n\r\n");
    }
}
