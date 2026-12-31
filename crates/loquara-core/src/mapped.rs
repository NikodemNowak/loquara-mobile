//! Keeps big blocks of memory in temporary files.
//!
//! iOS ends a keyboard that uses more than some tens of megabytes, but counts only memory it could
//! not write back to a file. Recognition needs several times that: TinyASR repacks every weight while
//! loading, so mapping the model file itself would not help, and works with big buffers. After
//! [`enable`] all of that lives in unlinked files instead.

use std::alloc::{GlobalAlloc, Layout, System};
use std::collections::BTreeMap;
use std::ptr;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Mutex, MutexGuard, PoisonError};

/// The memory page of Apple's phones. Smaller blocks stay in ordinary memory.
const PAGE: usize = 16 * 1024;

static ENABLED: AtomicBool = AtomicBool::new(false);

static BLOCKS: Mutex<Blocks> = Mutex::new(Blocks {
    used: BTreeMap::new(),
    free: BTreeMap::new(),
});

/// Applies to the whole process, for as long as it runs.
pub fn enable() {
    ENABLED.store(true, Ordering::Release);
}

/// Gives back the blocks that are kept for reuse.
pub fn trim() {
    let free = std::mem::take(&mut blocks().free);
    for ((size, address), ()) in free {
        // SAFETY: a free block comes from `map` and nobody uses it any more.
        unsafe { libc::munmap(ptr::with_exposed_provenance_mut(address), size) };
    }
}

/// Sizes and addresses of the file-backed blocks. The maps themselves need only small pieces of
/// memory, so changing them never comes back here.
struct Blocks {
    /// Address to size.
    used: BTreeMap<usize, usize>,
    /// Making a file for every buffer would take longer than the recognition.
    free: BTreeMap<(usize, usize), ()>,
}

impl Blocks {
    fn take_free(&mut self, size: usize) -> Option<*mut u8> {
        let (&(found, address), ()) = self.free.range((size, 0)..(2 * size, 0)).next()?;
        self.free.remove(&(found, address));
        self.used.insert(address, found);
        Some(ptr::with_exposed_provenance_mut(address))
    }

    fn is_used(&self, block: *mut u8) -> bool {
        self.used.contains_key(&block.addr())
    }
}

fn blocks() -> MutexGuard<'static, Blocks> {
    BLOCKS.lock().unwrap_or_else(PoisonError::into_inner)
}

/// Whether blocks of this size may be file-backed.
fn is_big(size: usize) -> bool {
    size >= PAGE && ENABLED.load(Ordering::Acquire)
}

struct Allocator;

#[global_allocator]
static ALLOCATOR: Allocator = Allocator;

impl Allocator {
    /// The flag tells whether the block is new, and so zeroed.
    fn take(&self, size: usize) -> Option<(*mut u8, bool)> {
        let size = size.checked_next_multiple_of(PAGE)?;
        let free = blocks().take_free(size);
        if let Some(block) = free {
            return Some((block, false));
        }
        let block = map(size)?;
        blocks().used.insert(block.expose_provenance(), size);
        Some((block, true))
    }
}

// SAFETY: every block comes from `System` or from `map` and goes back to where it came from. Mapped
// blocks start at a page, which is more than any alignment asked for here.
unsafe impl GlobalAlloc for Allocator {
    unsafe fn alloc(&self, layout: Layout) -> *mut u8 {
        if is_big(layout.size())
            && let Some((block, _)) = self.take(layout.size())
        {
            return block;
        }
        // SAFETY: the caller keeps the rules of `GlobalAlloc`, which are those of `System` too.
        unsafe { System.alloc(layout) }
    }

    unsafe fn alloc_zeroed(&self, layout: Layout) -> *mut u8 {
        if is_big(layout.size())
            && let Some((block, is_new)) = self.take(layout.size())
        {
            if !is_new {
                // SAFETY: the block is at least this big and belongs to nobody else.
                unsafe { ptr::write_bytes(block, 0, layout.size()) };
            }
            return block;
        }
        // SAFETY: the caller keeps the rules of `GlobalAlloc`, which are those of `System` too.
        unsafe { System.alloc_zeroed(layout) }
    }

    unsafe fn dealloc(&self, block: *mut u8, layout: Layout) {
        if is_big(layout.size()) {
            let mut blocks = blocks();
            if let Some(size) = blocks.used.remove(&block.addr()) {
                blocks.free.insert((size, block.addr()), ());
                return;
            }
        }
        // SAFETY: the block is not one of ours, so it comes from `System`.
        unsafe { System.dealloc(block, layout) }
    }

    unsafe fn realloc(&self, block: *mut u8, layout: Layout, new_size: usize) -> *mut u8 {
        let is_mapped = is_big(layout.size()) && blocks().is_used(block);
        if !is_mapped && !is_big(new_size) {
            // SAFETY: as above, and it stays there.
            return unsafe { System.realloc(block, layout, new_size) };
        }
        // SAFETY: the new block is another one, both hold what is copied, and the caller promises that
        // the new size suits the alignment.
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
    let length = libc::off_t::try_from(size).ok()?;
    let template = std::env::temp_dir().join("loquara-XXXXXX");
    let mut path = template.into_os_string().into_encoded_bytes();
    path.push(0);
    // SAFETY: the path ends with a zero, the file is open until the end, and what is mapped is new.
    unsafe {
        let file = libc::mkstemp(path.as_mut_ptr().cast());
        if file < 0 {
            return None;
        }
        libc::unlink(path.as_ptr().cast());
        // Running out of space later, while writing to memory, would crash.
        let mut space = libc::fstore_t {
            fst_flags: libc::F_ALLOCATEALL,
            fst_posmode: libc::F_PEOFPOSMODE,
            fst_offset: 0,
            fst_length: length,
            fst_bytesalloc: 0,
        };
        let is_ready = libc::fcntl(file, libc::F_PREALLOCATE, &mut space) == 0
            && libc::ftruncate(file, length) == 0;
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
        blocks().is_used(v.as_ptr().cast_mut())
    }

    #[test]
    fn only_big_blocks_are_file_backed() {
        let before = vec![1_u8; PAGE];
        enable();
        let big = vec![7_u8; PAGE];
        assert!(is_file_backed(&big));
        assert!(!is_file_backed(&vec![7_u8; PAGE - 1]));
        assert!(big.iter().all(|&b| b == 7));
        drop(before);
    }

    #[test]
    fn blocks_keep_their_content_when_they_move() {
        let mut data = vec![1_u8; 100];
        enable();
        data.resize(3 * PAGE, 2);
        assert!(is_file_backed(&data));
        data.truncate(200);
        data.shrink_to_fit();
        assert!(!is_file_backed(&data));
        assert_eq!((data[99], data[100], data[199]), (1, 2, 2));
    }

    #[test]
    fn reused_blocks_are_zeroed_when_asked() {
        enable();
        for _ in 0..3 {
            let mut data = vec![0_u8; 5 * PAGE];
            assert!(data.iter().all(|&b| b == 0));
            data.fill(9);
        }
        trim();
        assert!(vec![0_u8; 5 * PAGE].iter().all(|&b| b == 0));
    }
}
