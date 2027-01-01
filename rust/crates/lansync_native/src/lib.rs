//! Нативные адаптеры LAN Sync, собранные на донорских open-source крейтах:
//! * `arboard` (1Password/arboard, MIT OR Apache-2.0) — системный буфер обмена;
//! * `sysinfo` (GuillaumeGomez/sysinfo, MIT) — телеметрия CPU/RAM/дисков/батареи;
//! * `notify` (notify-rs/notify, CC0-1.0/MIT) — наблюдение за горячими папками;
//! * `self-replace` (mitsuhiko/self-replace, Apache-2.0) — атомарная замена бинарника.
//!
//! Крейт собирается как cdylib (`lansync_native.dll` / `liblansync_native.so`)
//! и подключается к Flutter через `dart:ffi`. Все FFI-функции работают только с
//! UTF-8 данными, проверяют длины/буферы и не логируют секреты.

use std::os::raw::{c_char, c_int};
use std::path::{Path, PathBuf};
use std::sync::mpsc::{self, Receiver};
use std::sync::{Arc, Mutex};

use notify::{RecommendedWatcher, RecursiveMode, Watcher};
use serde::Serialize;
#[cfg(not(windows))]
use sysinfo::Disks;
use sysinfo::System;

/// Суммарные объём и свободное место на локальных дисках без блокирующих
/// IOCTL: на Windows используется `GetDiskFreeSpaceExW` по списку
/// `GetLogicalDriveStringsW` (sysinfo `Disks` на проблемных/зашифрованных
/// томах может зависнуть), на остальных ОС — `sysinfo::Disks`.
#[cfg(windows)]
fn disk_space_totals() -> (u64, u64) {
    use std::collections::HashSet;
    use std::sync::{Mutex, OnceLock};
    use std::time::Duration;

    #[link(name = "kernel32")]
    extern "system" {
        fn GetLogicalDriveStringsW(n_buffer_length: u32, lp_buffer: *mut u16) -> u32;
        fn GetDriveTypeW(lp_root_path_name: *const u16) -> u32;
        fn GetDiskFreeSpaceExW(
            lp_directory_name: *const u16,
            lp_free_bytes_available_to_caller: *mut u64,
            lp_total_number_of_bytes: *mut u64,
            lp_total_number_of_free_bytes: *mut u64,
        ) -> i32;
    }
    const DRIVE_REMOVABLE: u32 = 2;
    const DRIVE_FIXED: u32 = 3;

    /// Корни дисков, чей опрос завис (например, зашифрованный/недоступный том):
    /// запоминаем и больше не трогаем, чтобы не плодить заблокированные потоки.
    static STUCK_ROOTS: OnceLock<Mutex<HashSet<Vec<u16>>>> = OnceLock::new();

    fn probe_drive(root: Vec<u16>) -> (u64, u64) {
        unsafe {
            let drive_type = GetDriveTypeW(root.as_ptr());
            if drive_type != DRIVE_FIXED && drive_type != DRIVE_REMOVABLE {
                return (0, 0);
            }
            let mut available = 0u64;
            let mut total_bytes = 0u64;
            let mut free_bytes = 0u64;
            if GetDiskFreeSpaceExW(
                root.as_ptr(),
                &mut available,
                &mut total_bytes,
                &mut free_bytes,
            ) != 0
            {
                (total_bytes, free_bytes)
            } else {
                (0, 0)
            }
        }
    }

    unsafe {
        let needed = GetLogicalDriveStringsW(0, std::ptr::null_mut());
        if needed == 0 {
            return (0, 0);
        }
        let mut buffer = vec![0u16; needed as usize + 1];
        let written = GetLogicalDriveStringsW(buffer.len() as u32, buffer.as_mut_ptr());
        if written == 0 {
            return (0, 0);
        }
        let stuck_lock = STUCK_ROOTS.get_or_init(|| Mutex::new(HashSet::new()));
        let mut total: u64 = 0;
        let mut free: u64 = 0;
        let mut start = 0usize;
        let written = written as usize;
        while start < written {
            let Some(offset) = buffer[start..written].iter().position(|&unit| unit == 0) else {
                break;
            };
            let end = start + offset;
            if end == start {
                break;
            }
            let mut root: Vec<u16> = buffer[start..end].to_vec();
            root.push(0);
            let already_stuck = stuck_lock
                .lock()
                .map(|set| set.contains(&root))
                .unwrap_or(false);
            if !already_stuck {
                let (sender, receiver) = mpsc::channel();
                let thread_root = root.clone();
                std::thread::spawn(move || {
                    let _ = sender.send(probe_drive(thread_root));
                });
                match receiver.recv_timeout(Duration::from_millis(200)) {
                    Ok((drive_total, drive_free)) => {
                        total = total.saturating_add(drive_total);
                        free = free.saturating_add(drive_free);
                    }
                    Err(_) => {
                        if let Ok(mut set) = stuck_lock.lock() {
                            set.insert(root.clone());
                        }
                    }
                }
            }
            start = end + 1;
        }
        (total, free)
    }
}

#[cfg(not(windows))]
fn disk_space_totals() -> (u64, u64) {
    let disks = Disks::new_with_refreshed_list();
    let total: u64 = disks.iter().map(|disk| disk.total_space()).sum();
    let free: u64 = disks.iter().map(|disk| disk.available_space()).sum();
    (total, free)
}

/// Число процессов Windows через Toolhelp-снимок (без полного перечисления
/// sysinfo `refresh_processes`, которое может зависать на отдельных системах).
#[cfg(windows)]
fn process_count() -> usize {
    #[link(name = "kernel32")]
    extern "system" {
        fn CreateToolhelp32Snapshot(dw_flags: u32, th32_process_id: u32) -> isize;
        fn Process32FirstW(h_snapshot: isize, lppe: *mut ProcessEntry32W) -> i32;
        fn Process32NextW(h_snapshot: isize, lppe: *mut ProcessEntry32W) -> i32;
        fn CloseHandle(h_object: isize) -> i32;
    }
    #[repr(C)]
    struct ProcessEntry32W {
        dw_size: u32,
        cnt_usage: u32,
        th32_process_id: u32,
        th32_default_heap_id: usize,
        th32_module_id: u32,
        cnt_threads: u32,
        th32_parent_process_id: u32,
        pc_pri_class_base: i32,
        dw_flags: u32,
        sz_exe_file: [u16; 260],
    }
    const TH32CS_SNAPPROCESS: u32 = 0x0000_0002;
    unsafe {
        let snapshot = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
        if snapshot == 0 || snapshot == -1 {
            return 0;
        }
        let mut entry: ProcessEntry32W = std::mem::zeroed();
        entry.dw_size = std::mem::size_of::<ProcessEntry32W>() as u32;
        let mut count = 0usize;
        if Process32FirstW(snapshot, &mut entry) != 0 {
            loop {
                count += 1;
                if Process32NextW(snapshot, &mut entry) == 0 {
                    break;
                }
            }
        }
        CloseHandle(snapshot);
        count
    }
}

/// CPU/RAM/процессы: на Windows без `System::new_all()` (его полное
/// перечисление процессов может зависнуть), процессы — через Toolhelp.
#[cfg(windows)]
fn collect_system_metrics() -> (f32, u64, u64, usize) {
    let mut system = System::new();
    system.refresh_memory();
    system.refresh_cpu_usage();
    (
        system.global_cpu_info().cpu_usage(),
        system.total_memory(),
        system.used_memory(),
        process_count(),
    )
}

#[cfg(not(windows))]
fn collect_system_metrics() -> (f32, u64, u64, usize) {
    let mut system = System::new_all();
    system.refresh_memory();
    system.refresh_cpu_usage();
    (
        system.global_cpu_info().cpu_usage(),
        system.total_memory(),
        system.used_memory(),
        system.processes().len(),
    )
}

const VERSION: &[u8] = b"lansync-native/1.0.0\0";

#[derive(Debug, Serialize, PartialEq)]
pub struct Telemetry {
    pub cpu_usage_percent: f32,
    pub memory_total_bytes: u64,
    pub memory_used_bytes: u64,
    pub memory_used_percent: f32,
    pub disk_free_bytes: u64,
    pub disk_total_bytes: u64,
    pub disk_free_percent: f32,
    pub process_count: usize,
}

/// Собирает снимок телеметрии через `sysinfo` (реальные данные ОС).
pub fn collect_telemetry() -> Telemetry {
    let (cpu_usage, total_mem, used_mem, processes) = collect_system_metrics();
    let used_percent = if total_mem > 0 {
        (used_mem as f64 / total_mem as f64 * 100.0) as f32
    } else {
        0.0
    };
    let (disk_total, disk_free) = disk_space_totals();
    let disk_free_percent = if disk_total > 0 {
        (disk_free as f64 / disk_total as f64 * 100.0) as f32
    } else {
        0.0
    };
    Telemetry {
        cpu_usage_percent: cpu_usage,
        memory_total_bytes: total_mem,
        memory_used_bytes: used_mem,
        memory_used_percent: used_percent,
        disk_free_bytes: disk_free,
        disk_total_bytes: disk_total,
        disk_free_percent,
        process_count: processes,
    }
}

/// Читает текст из системного буфера обмена через `arboard` (десктоп).
#[cfg(not(target_os = "android"))]
pub fn clipboard_read_text() -> Result<String, String> {
    let mut clipboard =
        arboard::Clipboard::new().map_err(|error| format!("clipboard open: {error}"))?;
    clipboard
        .get_text()
        .map_err(|error| format!("clipboard read: {error}"))
}

/// На Android буфер обмена принадлежит приложению (ClipboardManager через
/// платформенный канал), донорский `arboard` платформу не поддерживает.
#[cfg(target_os = "android")]
pub fn clipboard_read_text() -> Result<String, String> {
    Err("arboard clipboard is not available on Android; use platform channel".to_string())
}

/// Записывает текст в системный буфер обмена через `arboard` (десктоп).
#[cfg(not(target_os = "android"))]
pub fn clipboard_write_text(text: &str) -> Result<(), String> {
    if text.len() > 16 * 1024 * 1024 {
        return Err("clipboard text is too large".to_string());
    }
    let mut clipboard =
        arboard::Clipboard::new().map_err(|error| format!("clipboard open: {error}"))?;
    clipboard
        .set_text(text.to_string())
        .map_err(|error| format!("clipboard write: {error}"))
}

/// На Android запись в буфер обмена выполняется приложением (ClipboardManager).
#[cfg(target_os = "android")]
pub fn clipboard_write_text(text: &str) -> Result<(), String> {
    if text.len() > 16 * 1024 * 1024 {
        return Err("clipboard text is too large".to_string());
    }
    Err("arboard clipboard is not available on Android; use platform channel".to_string())
}

/// Наблюдатель за горячей папкой на базе `notify` (реальные события ФС).
pub struct HotFolderWatcher {
    watcher: Option<RecommendedWatcher>,
    receiver: Receiver<notify::Result<notify::Event>>,
}

impl HotFolderWatcher {
    pub fn start(path: impl AsRef<Path>) -> Result<Self, String> {
        let (sender, receiver) = mpsc::channel();
        let mut watcher = notify::recommended_watcher(move |event| {
            let _ = sender.send(event);
        })
        .map_err(|error| format!("watcher create: {error}"))?;
        let root = path.as_ref();
        watcher
            .watch(root, RecursiveMode::Recursive)
            .map_err(|error| format!("watcher watch: {error}"))?;
        Ok(Self {
            watcher: Some(watcher),
            receiver,
        })
    }

    /// Забирает накопленные события без блокировки (пути/виды событий).
    pub fn drain(&self) -> Vec<(PathBuf, String)> {
        let mut result = Vec::new();
        while let Ok(event) = self.receiver.try_recv() {
            if let Ok(event) = event {
                let kind = format!("{:?}", event.kind);
                for path in event.paths {
                    result.push((path, kind.clone()));
                }
            }
        }
        result
    }

    pub fn stop(&mut self) {
        self.watcher = None;
    }
}

impl Drop for HotFolderWatcher {
    fn drop(&mut self) {
        self.stop();
    }
}

/// Безопасная замена текущего исполняемого файла через `self_replace`
/// (Windows/Linux/macOS; на Android обновление APK идёт через установщик).
#[cfg(not(target_os = "android"))]
pub fn replace_current_executable(new_binary: &Path) -> Result<(), String> {
    if !new_binary.is_file() {
        return Err("new binary does not exist".to_string());
    }
    self_replace::self_replace(new_binary).map_err(|error| format!("self replace: {error}"))
}

/// На Android `self-replace` не поддерживается: APK обновляется пакетным
/// установщиком с проверкой подписи.
#[cfg(target_os = "android")]
pub fn replace_current_executable(new_binary: &Path) -> Result<(), String> {
    if !new_binary.is_file() {
        return Err("new binary does not exist".to_string());
    }
    Err("self-replace is not supported on Android; use the package installer".to_string())
}

/// Потокобезопасный наблюдатель для FFI-обёртки.
#[allow(dead_code)]
pub struct SharedWatcher(Arc<Mutex<Option<HotFolderWatcher>>>);

impl Default for SharedWatcher {
    fn default() -> Self {
        Self::new()
    }
}

impl SharedWatcher {
    pub fn new() -> Self {
        Self(Arc::new(Mutex::new(None)))
    }

    pub fn start(&self, path: &Path) -> Result<(), String> {
        let watcher = HotFolderWatcher::start(path)?;
        let mut guard = self
            .0
            .lock()
            .map_err(|_| "watcher lock poisoned".to_string())?;
        *guard = Some(watcher);
        Ok(())
    }

    pub fn drain(&self) -> Vec<(PathBuf, String)> {
        match self.0.lock() {
            Ok(guard) => guard.as_ref().map(|w| w.drain()).unwrap_or_default(),
            Err(_) => Vec::new(),
        }
    }

    pub fn stop(&self) {
        if let Ok(mut guard) = self.0.lock() {
            if let Some(watcher) = guard.as_mut() {
                watcher.stop();
            }
            *guard = None;
        }
    }
}

fn write_c_string(value: &str, out: *mut c_char, capacity: usize) -> isize {
    if out.is_null() || capacity == 0 {
        return -1;
    }
    let bytes = value.as_bytes();
    if bytes.len() + 1 > capacity {
        return -(bytes.len() as isize) - 1;
    }
    // SAFETY: вызывающая сторона передала валидный буфер ёмкостью capacity.
    unsafe {
        std::ptr::copy_nonoverlapping(bytes.as_ptr(), out.cast::<u8>(), bytes.len());
        *out.add(bytes.len()) = 0;
    }
    bytes.len() as isize
}

/// Возвращает статическую строку версии (NUL-terminated).
#[no_mangle]
pub extern "C" fn lansync_native_version() -> *const c_char {
    VERSION.as_ptr().cast::<c_char>()
}

/// Пишет JSON телеметрии в буфер; возвращает длину или отрицательное значение
/// `-(required_len) - 1`, если буфер мал.
///
/// # Safety
/// `out` должен указывать на валидный буфер ёмкостью не менее `capacity` байт.
#[no_mangle]
#[allow(clippy::not_unsafe_ptr_arg_deref)]
pub extern "C" fn lansync_native_telemetry_json(out: *mut c_char, capacity: usize) -> isize {
    match serde_json::to_string(&collect_telemetry()) {
        Ok(json) => write_c_string(&json, out, capacity),
        Err(_) => -1,
    }
}

/// Читает системный буфер обмена в UTF-8 буфер; при ошибке возвращает -1.
///
/// # Safety
/// `out` должен указывать на валидный буфер ёмкостью не менее `capacity` байт.
#[no_mangle]
#[allow(clippy::not_unsafe_ptr_arg_deref)]
pub extern "C" fn lansync_native_clipboard_read(out: *mut c_char, capacity: usize) -> isize {
    match clipboard_read_text() {
        Ok(text) => write_c_string(&text, out, capacity),
        Err(_) => -1,
    }
}

/// Записывает UTF-8 текст в системный буфер обмена; 0 — успех, иначе ошибка.
///
/// # Safety
/// `ptr` должен указывать на валидную память длиной `len` байт.
#[no_mangle]
#[allow(clippy::not_unsafe_ptr_arg_deref)]
pub extern "C" fn lansync_native_clipboard_write(ptr: *const u8, len: usize) -> c_int {
    if ptr.is_null() || len == 0 || len > 16 * 1024 * 1024 {
        return -1;
    }
    // SAFETY: вызывающая сторона передала валидный указатель и длину.
    let slice = unsafe { std::slice::from_raw_parts(ptr, len) };
    let Ok(text) = std::str::from_utf8(slice) else {
        return -2;
    };
    match clipboard_write_text(text) {
        Ok(()) => 0,
        Err(_) => -3,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn telemetry_contains_real_metrics() {
        let telemetry = collect_telemetry();
        assert!(telemetry.memory_total_bytes > 0);
        assert!(telemetry.memory_used_bytes <= telemetry.memory_total_bytes);
        assert!(telemetry.memory_used_percent >= 0.0 && telemetry.memory_used_percent <= 100.0);
        assert!(telemetry.process_count > 0);
        assert!(telemetry.disk_total_bytes > 0);
        assert!(telemetry.disk_free_bytes <= telemetry.disk_total_bytes);
    }

    #[test]
    fn version_and_ffi_buffer_contract() {
        let version = unsafe { std::ffi::CStr::from_ptr(lansync_native_version()) };
        assert_eq!(version.to_str().unwrap(), "lansync-native/1.0.0");
        let mut buffer = [0i8; 2048];
        let len = lansync_native_telemetry_json(buffer.as_mut_ptr(), buffer.len());
        assert!(len > 0);
        let json = unsafe { std::ffi::CStr::from_ptr(buffer.as_ptr()) }
            .to_str()
            .unwrap();
        let parsed: serde_json::Value = serde_json::from_str(json).unwrap();
        assert!(parsed["memory_total_bytes"].as_u64().unwrap() > 0);
        assert!(lansync_native_telemetry_json(buffer.as_mut_ptr(), 2) < 0);
        assert_eq!(lansync_native_clipboard_read(std::ptr::null_mut(), 0), -1);
        assert_eq!(lansync_native_clipboard_write(std::ptr::null(), 0), -1);
    }

    #[test]
    fn clipboard_write_validation() {
        assert_eq!(lansync_native_clipboard_write(std::ptr::null(), 3), -1);
        assert_eq!(
            lansync_native_clipboard_write([0xffu8, 0xfe].as_ptr(), 2),
            -2
        );
    }

    #[test]
    fn hot_folder_watcher_reports_changes() {
        let dir = std::env::temp_dir().join(format!("lansync_native_watch_{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let mut watcher = HotFolderWatcher::start(&dir).unwrap();
        let file = dir.join("note.txt");
        std::fs::write(&file, b"hello").unwrap();
        let mut found = false;
        for _ in 0..80 {
            std::thread::sleep(std::time::Duration::from_millis(25));
            if watcher.drain().iter().any(|(path, _)| path == &file) {
                found = true;
                break;
            }
        }
        assert!(found, "notify should report created/modified file");
        watcher.stop();
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn shared_watcher_lifecycle() {
        let dir =
            std::env::temp_dir().join(format!("lansync_native_shared_{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let shared = SharedWatcher::new();
        shared.start(&dir).unwrap();
        let file = dir.join("a.bin");
        std::fs::write(&file, b"x").unwrap();
        std::thread::sleep(std::time::Duration::from_millis(150));
        let _ = shared.drain();
        shared.stop();
        assert!(shared.drain().is_empty());
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn replace_rejects_missing_file() {
        let result = replace_current_executable(Path::new("definitely-missing-lansync-binary"));
        assert!(result.is_err());
    }

    #[test]
    fn write_c_string_handles_small_buffer() {
        let mut small = [0i8; 4];
        let needed = write_c_string("abcdef", small.as_mut_ptr(), small.len());
        assert_eq!(needed, -7);
        let mut exact = [0i8; 7];
        let written = write_c_string("abcdef", exact.as_mut_ptr(), exact.len());
        assert_eq!(written, 6);
    }
}
