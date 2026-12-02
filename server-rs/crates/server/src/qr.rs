//! QR code PNG (box 10 px, border 2 modules, error correction M; like Python `qrcode.make`).
use gb_core::error::{ApiError, ApiResult};

pub fn qr_png(text: &str) -> ApiResult<Vec<u8>> {
    let code = qrcode::QrCode::with_error_correction_level(text.as_bytes(), qrcode::EcLevel::M)
        .map_err(ApiError::internal)?;
    let w = code.width();
    let colors = code.to_colors();
    let (box_px, border) = (10usize, 2usize);
    let size = (w + 2 * border) * box_px;
    let mut pixels = vec![255u8; size * size];
    for y in 0..w {
        for x in 0..w {
            if colors[y * w + x] == qrcode::Color::Dark {
                for dy in 0..box_px {
                    let row = (y + border) * box_px + dy;
                    let start = row * size + (x + border) * box_px;
                    pixels[start..start + box_px].fill(0);
                }
            }
        }
    }
    let mut out = Vec::new();
    {
        let mut enc = png::Encoder::new(&mut out, size as u32, size as u32);
        enc.set_color(png::ColorType::Grayscale);
        enc.set_depth(png::BitDepth::Eight);
        let mut wr = enc.write_header().map_err(ApiError::internal)?;
        wr.write_image_data(&pixels).map_err(ApiError::internal)?;
    }
    Ok(out)
}
