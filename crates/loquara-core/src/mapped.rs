//! Loads models into file-backed memory.
//!
//! iOS ends a keyboard that uses more than some tens of megabytes, but counts only memory it could
//! not write back to a file. TinyASR repacks every weight while loading, so mapping the model file
//! itself would not help. Instead, big blocks allocated within [`load`] live in unlinked temporary
//! files.

use std::alloc::{GlobalAlloc, Layout, System};
use std::cell::Cell;
use std::ptr;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Mutex, PoisonError};

/// Smaller blocks are not worth a file of their own.
const MIN_SIZE: usize = 64 * 1024;

thread_local! {
    static LOADING: Cell<bool> = const { Cell::new(false) };
}

/// Runs `body`; the big blocks it allocates on this thread are file-backed for as long as they live.
pub fn load<T>(body: impl FnOnce() -> T) -> T {
    struct Restore(bool);
    impl Drop for Restore {
        fn drop(&mut self) {
            LOADING.set(self.0);
        }
    }
    let _restore = Restore(LOADING.replace(true));
    body()
}

struct Allocator;

#[global_allocator]
static ALLOCATOR: Allocator = Allocator;

/// Addresses of the file-backed blocks. Its own memory is far below [`MIN_SIZE`], so changing it
/// never comes back here.
static BLOCKS: Mutex<Vec<usize>> = Mutex::new(Vec::new());
static BLOCK_COUNT: AtomicUsize = AtomicUsize::new(0);

fn remember(block: *mut u8) {
    let mut blocks = BLOCKS.lock().unwrap_or_else(PoisonError::into_inner);
    blocks.push(block.addr());
    BLOCK_COUNT.store(blocks.len(), Ordering::Release);
}

fn is_mapped(block: *mut u8, size: usize) -> bool {
    size >= MIN_SIZE
        && BLOCK_COUNT.load(Ordering::Acquire) > 0
        && BLOCKS
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .contains(&block.addr())
}

fn forget(block: *mut u8) {
    let mut blocks = BLOCKS.lock().unwrap_or_else(PoisonError::into_inner);
    blocks.retain(|&b| b != block.addr());
    BLOCK_COUNT.store(blocks.len(), Ordering::Release);
}

fn wants_file(size: usize) -> bool {
    size >= MIN_SIZE && LOADING.try_with(Cell::get).unwrap_or(false)
}

// SAFETY: every block comes from `System` or from `map`, and goes back to where it came from. Mapped
// blocks are zeroed and aligned to a page, which is more than any `Layout` here asks for.
unsafe impl GlobalAlloc for Allocator {
    unsafe fn alloc(&self, layout: Layout) -> *mut u8 {
        if wants_file(layout.size())
            && let Some(block) = map(layout.size())
        {
            remember(block);
            return block;
        }
        unsafe { System.alloc(layout) }
    }

    unsafe fn alloc_zeroed(&self, layout: Layout) -> *mut u8 {
        if wants_file(layout.size()) {
            return unsafe { self.alloc(layout) };
        }
        unsafe { System.alloc_zeroed(layout) }
    }

    unsafe fn dealloc(&self, block: *mut u8, layout: Layout) {
        if is_mapped(block, layout.size()) {
            // First, as another thread may get the same address right after.
            forget(block);
            unsafe { libc::munmap(block.cast(), layout.size()) };
        } else {
            unsafe { System.dealloc(block, layout) }
        }
    }

    unsafe fn realloc(&self, block: *mut u8, layout: Layout, new_size: usize) -> *mut u8 {
        if !wants_file(new_size) && !is_mapped(block, layout.size()) {
            return unsafe { System.realloc(block, layout, new_size) };
        }
        unsafe {
            let moved = self.alloc(Layout::from_size_align_unchecked(new_size, layout.align()));
            if !moved.is_null() {
                ptr::copy_nonoverlapping(block, moved, layout.size().min(new_size));
                self.dealloc(block, layout);
            }
            moved
        }
    }
}

/// None when there is no space for a file; the block then goes to ordinary memory.
fn map(size: usize) -> Option<*mut u8> {
    let template = std::env::temp_dir().join("loquara-XXXXXX");
    let mut path = template.into_os_string().into_encoded_bytes();
    path.push(0);
    unsafe {
        let file = libc::mkstemp(path.as_mut_ptr().cast());
        if file < 0 {
            return None;
        }
        libc::unlink(path.as_ptr().cast());
        // A write to a mapping cannot fail politely, so the space is taken in advance.
        let mut space = libc::fstore_t {
            fst_flags: libc::F_ALLOCATEALL,
            fst_posmode: libc::F_PEOFPOSMODE,
            fst_offset: 0,
            fst_length: size as libc::off_t,
            fst_bytesalloc: 0,
        };
        let is_ready = libc::fcntl(file, libc::F_PREALLOCATE, &mut space) == 0
            && libc::ftruncate(file, size as libc::off_t) == 0;
        let block = if is_ready {
            let access = libc::PROT_READ | libc::PROT_WRITE;
            libc::mmap(ptr::null_mut(), size, access, libc::MAP_SHARED, file, 0)
        } else {
            libc::MAP_FAILED
        };
        libc::close(file);
        (block != libc::MAP_FAILED).then_some(block.cast())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn is_file_backed(v: &[u8]) -> bool {
        is_mapped(v.as_ptr().cast_mut(), v.len())
    }

    #[test]
    fn only_big_blocks_allocated_while_loading_are_file_backed() {
        let (big, small) = load(|| (vec![7_u8; MIN_SIZE], vec![7_u8; 100]));
        assert!(is_file_backed(&big));
        assert!(!is_file_backed(&small));
        assert!(!is_file_backed(&vec![7_u8; MIN_SIZE]));
        assert!(big.iter().all(|&b| b == 7));
    }

    #[test]
    fn blocks_keep_their_content_when_they_move() {
        let mut data = load(|| vec![1_u8; MIN_SIZE]);
        data.resize(3 * MIN_SIZE, 2);
        assert!(!is_file_backed(&data));
        load(|| data.resize(4 * MIN_SIZE, 3));
        let sums: Vec<_> = data
            .chunks(MIN_SIZE)
            .map(|c| (c[0], c[MIN_SIZE - 1]))
            .collect();
        assert_eq!(sums, [(1, 1), (2, 2), (2, 2), (3, 3)]);
    }

    #[test]
    fn zeroed_blocks_are_zeroed() {
        assert!(load(|| vec![0_u8; MIN_SIZE]).iter().all(|&b| b == 0));
    }
}
