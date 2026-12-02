//! Memory / CPU numbers for `/admin/stats` and the label RAM gate (SPEC 17: free physical RAM =
//! Linux `MemAvailable` / Windows `ullAvailPhys`; unknown = allowed).
//!
//! On Windows this module calls three kernel32/psapi functions; that is the ONLY `unsafe` in the code base
//! (plain FFI calls with stack-allocated, correctly sized structs; no pointers are kept).
#![allow(unsafe_code)]

#[derive(Debug, Clone, Copy, Default)]
pub struct Mem {
    pub total: u64,
    pub available: u64,
}

/// Physical memory (bytes). None when unknown.
pub fn memory() -> Option<Mem> {
    #[cfg(target_os = "linux")]
    {
        let t = std::fs::read_to_string("/proc/meminfo").ok()?;
        let mut total = None;
        let mut avail = None;
        for line in t.lines() {
            let mut it = line.split_whitespace();
            match it.next() {
                Some("MemTotal:") => total = it.next().and_then(|v| v.parse::<u64>().ok()),
                Some("MemAvailable:") => avail = it.next().and_then(|v| v.parse::<u64>().ok()),
                _ => {}
            }
        }
        Some(Mem {
            total: total? * 1024,
            available: avail? * 1024,
        })
    }
    #[cfg(windows)]
    {
        use windows_sys::Win32::System::SystemInformation::{GlobalMemoryStatusEx, MEMORYSTATUSEX};
        let mut ms: MEMORYSTATUSEX = unsafe { std::mem::zeroed() };
        ms.dwLength = std::mem::size_of::<MEMORYSTATUSEX>() as u32;
        // SAFETY: ms is a valid, correctly sized MEMORYSTATUSEX with dwLength set.
        let ok = unsafe { GlobalMemoryStatusEx(&mut ms) };
        if ok == 0 {
            return None;
        }
        Some(Mem {
            total: ms.ullTotalPhys,
            available: ms.ullAvailPhys,
        })
    }
    #[cfg(not(any(target_os = "linux", windows)))]
    {
        None
    }
}

/// Free physical RAM in MB (label RAM gate).
pub fn free_ram_mb() -> Option<u64> {
    memory().map(|m| m.available / (1024 * 1024))
}

/// Resident set size of this process in bytes.
pub fn rss_bytes() -> Option<u64> {
    #[cfg(target_os = "linux")]
    {
        let t = std::fs::read_to_string("/proc/self/status").ok()?;
        for line in t.lines() {
            if let Some(rest) = line.strip_prefix("VmRSS:") {
                return rest
                    .split_whitespace()
                    .next()?
                    .parse::<u64>()
                    .ok()
                    .map(|k| k * 1024);
            }
        }
        None
    }
    #[cfg(windows)]
    {
        use windows_sys::Win32::System::ProcessStatus::{
            GetProcessMemoryInfo, PROCESS_MEMORY_COUNTERS,
        };
        use windows_sys::Win32::System::Threading::GetCurrentProcess;
        let mut pmc: PROCESS_MEMORY_COUNTERS = unsafe { std::mem::zeroed() };
        let cb = std::mem::size_of::<PROCESS_MEMORY_COUNTERS>() as u32;
        pmc.cb = cb;
        // SAFETY: pseudo handle of the current process; pmc is a valid out struct of size cb.
        let ok = unsafe { GetProcessMemoryInfo(GetCurrentProcess(), &mut pmc, cb) };
        if ok == 0 {
            return None;
        }
        Some(pmc.WorkingSetSize as u64)
    }
    #[cfg(not(any(target_os = "linux", windows)))]
    {
        None
    }
}

/// CPU time used by this process so far (seconds, user + system).
pub fn process_cpu_s() -> Option<f64> {
    #[cfg(target_os = "linux")]
    {
        let t = std::fs::read_to_string("/proc/self/stat").ok()?;
        let after = t.rsplit_once(')')?.1;
        let f: Vec<&str> = after.split_whitespace().collect();
        // fields after ")" start at index 0 = state; utime = 11, stime = 12 (clock ticks, assume 100 Hz)
        let ut: f64 = f.get(11)?.parse().ok()?;
        let stt: f64 = f.get(12)?.parse().ok()?;
        Some((ut + stt) / 100.0)
    }
    #[cfg(windows)]
    {
        use windows_sys::Win32::Foundation::FILETIME;
        use windows_sys::Win32::System::Threading::{GetCurrentProcess, GetProcessTimes};
        let mut c: FILETIME = unsafe { std::mem::zeroed() };
        let mut e: FILETIME = unsafe { std::mem::zeroed() };
        let mut k: FILETIME = unsafe { std::mem::zeroed() };
        let mut u: FILETIME = unsafe { std::mem::zeroed() };
        // SAFETY: four valid out FILETIME structs, current-process pseudo handle.
        let ok = unsafe { GetProcessTimes(GetCurrentProcess(), &mut c, &mut e, &mut k, &mut u) };
        if ok == 0 {
            return None;
        }
        let v =
            |f: &FILETIME| ((f.dwHighDateTime as u64) << 32 | f.dwLowDateTime as u64) as f64 / 1e7;
        Some(v(&k) + v(&u))
    }
    #[cfg(not(any(target_os = "linux", windows)))]
    {
        None
    }
}

/// Number of OS threads of this process (Linux only; None elsewhere).
pub fn thread_count() -> Option<u64> {
    #[cfg(target_os = "linux")]
    {
        let t = std::fs::read_to_string("/proc/self/status").ok()?;
        for line in t.lines() {
            if let Some(rest) = line.strip_prefix("Threads:") {
                return rest.trim().parse().ok();
            }
        }
        None
    }
    #[cfg(not(target_os = "linux"))]
    {
        None
    }
}

/// Free disk space (bytes) of the file system holding `path` (Linux via `df`-free statvfs is not in std:
/// best effort with `fs2`-free fallback: None when unknown).
pub fn disk_free_bytes(path: &std::path::Path) -> Option<u64> {
    #[cfg(windows)]
    {
        use std::os::windows::ffi::OsStrExt;
        use windows_sys::Win32::Storage::FileSystem::GetDiskFreeSpaceExW;
        let wide: Vec<u16> = path
            .as_os_str()
            .encode_wide()
            .chain(std::iter::once(0))
            .collect();
        let mut free: u64 = 0;
        // SAFETY: NUL-terminated wide string; out pointer to a local u64; other outs null (allowed).
        let ok = unsafe {
            GetDiskFreeSpaceExW(
                wide.as_ptr(),
                &mut free,
                std::ptr::null_mut(),
                std::ptr::null_mut(),
            )
        };
        if ok == 0 {
            return None;
        }
        Some(free)
    }
    #[cfg(not(windows))]
    {
        // `df -Pk <path>` is an external program; only used by /admin/stats (not a phone request path)
        let out = std::process::Command::new("df")
            .arg("-Pk")
            .arg(path)
            .output()
            .ok()?;
        let s = String::from_utf8_lossy(&out.stdout);
        let line = s.lines().nth(1)?;
        let avail: u64 = line.split_whitespace().nth(3)?.parse().ok()?;
        Some(avail * 1024)
    }
}
