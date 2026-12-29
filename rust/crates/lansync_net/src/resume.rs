//! План докачки `.part`: расчёт выровненного offset и оставшихся чанков.

use crate::NetError;

/// Максимальный размер чанка при докачке (64 МиБ).
pub const MAX_RESUME_CHUNK_SIZE: u64 = 64 * 1024 * 1024;

/// План возобновления передачи.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ResumePlan {
    pub total_size: u64,
    pub chunk_size: u64,
    /// Выровненный по границе чанка offset, с которого продолжаем.
    pub aligned_offset: u64,
    /// Если `true`, `.part` нужно усечь до `aligned_offset` (недописанный чанк).
    pub truncate_required: bool,
    /// Индекс следующего чанка (нумерация с 0).
    pub next_chunk_index: u64,
    /// Сколько чанков осталось получить.
    pub remaining_chunks: u64,
    /// Файл уже полностью получен.
    pub completed: bool,
}

/// Построить план докачки по общему размеру, размеру чанка и проверенному offset.
///
/// Невыровненный `verified_offset` (следствие аварийной записи) округляется
/// вниз до границы чанка, а `.part` помечается к усечению — байты недописанного
/// чанка будут запрошены и проверены заново.
pub fn plan_resume(
    total_size: u64,
    chunk_size: u64,
    verified_offset: u64,
) -> Result<ResumePlan, NetError> {
    if chunk_size == 0 || chunk_size > MAX_RESUME_CHUNK_SIZE {
        return Err(NetError::InvalidChunkSize(chunk_size));
    }
    if verified_offset > total_size {
        return Err(NetError::OffsetOutOfRange {
            offset: verified_offset,
            total: total_size,
        });
    }
    if total_size == 0 {
        return Ok(ResumePlan {
            total_size,
            chunk_size,
            aligned_offset: 0,
            truncate_required: false,
            next_chunk_index: 0,
            remaining_chunks: 0,
            completed: true,
        });
    }
    if verified_offset == total_size {
        return Ok(ResumePlan {
            total_size,
            chunk_size,
            aligned_offset: total_size,
            truncate_required: false,
            next_chunk_index: total_size.div_ceil(chunk_size),
            remaining_chunks: 0,
            completed: true,
        });
    }
    let aligned_offset = (verified_offset / chunk_size) * chunk_size;
    let truncate_required = aligned_offset != verified_offset;
    let remaining = total_size - aligned_offset;
    Ok(ResumePlan {
        total_size,
        chunk_size,
        aligned_offset,
        truncate_required,
        next_chunk_index: aligned_offset / chunk_size,
        remaining_chunks: remaining.div_ceil(chunk_size),
        completed: false,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn aligned_resume_mid_file() {
        let plan = plan_resume(10_000, 1_000, 3_000).unwrap();
        assert_eq!(plan.aligned_offset, 3_000);
        assert!(!plan.truncate_required);
        assert_eq!(plan.next_chunk_index, 3);
        assert_eq!(plan.remaining_chunks, 7);
        assert!(!plan.completed);
    }

    #[test]
    fn unaligned_offset_requires_truncate() {
        let plan = plan_resume(10_000, 1_000, 3_250).unwrap();
        assert_eq!(plan.aligned_offset, 3_000);
        assert!(plan.truncate_required);
        assert_eq!(plan.next_chunk_index, 3);
        assert_eq!(plan.remaining_chunks, 7);
        assert!(!plan.completed);
    }

    #[test]
    fn partial_last_chunk_counts_as_remaining() {
        let plan = plan_resume(10_001, 1_000, 9_000).unwrap();
        assert_eq!(plan.remaining_chunks, 2);
        assert_eq!(plan.next_chunk_index, 9);

        let plan = plan_resume(10_000, 1_000, 9_500).unwrap();
        assert_eq!(plan.aligned_offset, 9_000);
        assert!(plan.truncate_required);
        assert_eq!(plan.remaining_chunks, 1);
    }

    #[test]
    fn completed_and_empty_files() {
        let done = plan_resume(10_000, 1_000, 10_000).unwrap();
        assert!(done.completed);
        assert!(!done.truncate_required);
        assert_eq!(done.remaining_chunks, 0);
        assert_eq!(done.next_chunk_index, 10);

        // Последний неполный чанк + полный offset.
        let done2 = plan_resume(10_500, 1_000, 10_500).unwrap();
        assert!(done2.completed);
        assert_eq!(done2.remaining_chunks, 0);
        assert_eq!(done2.aligned_offset, 10_500);
        assert_eq!(done2.next_chunk_index, 11);

        let empty = plan_resume(0, 1024, 0).unwrap();
        assert!(empty.completed);
        assert_eq!(empty.remaining_chunks, 0);
        assert_eq!(empty.next_chunk_index, 0);
    }

    #[test]
    fn start_from_zero() {
        let plan = plan_resume(2_500, 1_000, 0).unwrap();
        assert_eq!(plan.aligned_offset, 0);
        assert_eq!(plan.next_chunk_index, 0);
        assert_eq!(plan.remaining_chunks, 3);
        assert!(!plan.completed);
        assert!(!plan.truncate_required);
    }

    #[test]
    fn negative_cases() {
        assert!(matches!(
            plan_resume(100, 0, 0),
            Err(NetError::InvalidChunkSize(0))
        ));
        assert!(matches!(
            plan_resume(100, MAX_RESUME_CHUNK_SIZE + 1, 0),
            Err(NetError::InvalidChunkSize(_))
        ));
        assert!(plan_resume(100, MAX_RESUME_CHUNK_SIZE, 0).is_ok());
        assert!(matches!(
            plan_resume(100, 10, 101),
            Err(NetError::OffsetOutOfRange {
                offset: 101,
                total: 100
            })
        ));
        assert!(plan_resume(0, 10, 1).is_err());
    }
}
