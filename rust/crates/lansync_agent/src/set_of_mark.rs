//! Set-of-Mark: сетка ячеек поверх скриншота, нормализованные координаты
//! VLM (0..1000) → экранные координаты с учётом мультимониторов и DPI.

use crate::AgentError;

/// Максимальная сторона сетки Set-of-Mark.
pub const MAX_GRID_DIM: u32 = 32;
/// Верхняя граница нормализованных координат VLM (per mille).
pub const NORMALIZED_MAX: f32 = 1_000.0;

/// Монитор в виртуальном рабочем столе.
///
/// `x`, `y` — левый верхний угол в координатах виртуального рабочего стола
/// (физические пиксели для per-monitor DPI aware приложения; могут быть
/// отрицательными для мониторов левее/выше основного). `scale_factor` —
/// масштаб DPI (1.0 = 100%, 1.5 = 150%).
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Monitor {
    pub id: u32,
    pub x: i32,
    pub y: i32,
    pub width: u32,
    pub height: u32,
    pub scale_factor: f32,
}

impl Monitor {
    pub fn new(
        id: u32,
        x: i32,
        y: i32,
        width: u32,
        height: u32,
        scale_factor: f32,
    ) -> Result<Self, AgentError> {
        if width == 0 || height == 0 {
            return Err(AgentError::InvalidParam(
                "размеры монитора должны быть > 0".into(),
            ));
        }
        if !scale_factor.is_finite() || scale_factor <= 0.0 {
            return Err(AgentError::InvalidParam(
                "scale_factor должен быть конечным и > 0".into(),
            ));
        }
        Ok(Self {
            id,
            x,
            y,
            width,
            height,
            scale_factor,
        })
    }

    /// Содержит ли монитор точку (физические координаты виртуального стола).
    pub fn contains(&self, px: f32, py: f32) -> bool {
        let left = self.x as f32;
        let top = self.y as f32;
        px >= left && px < left + self.width as f32 && py >= top && py < top + self.height as f32
    }
}

/// Прямоугольник в пикселях (локальные координаты скриншота монитора).
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Rect {
    pub x: f32,
    pub y: f32,
    pub width: f32,
    pub height: f32,
}

impl Rect {
    pub fn center(&self) -> (f32, f32) {
        (self.x + self.width / 2.0, self.y + self.height / 2.0)
    }

    pub fn contains(&self, px: f32, py: f32) -> bool {
        px >= self.x && px < self.x + self.width && py >= self.y && py < self.y + self.height
    }
}

/// Ячейка Set-of-Mark.
#[derive(Debug, Clone, PartialEq)]
pub struct MarkCell {
    pub mark_id: u32,
    pub row: u32,
    pub col: u32,
    pub rect: Rect,
}

/// Сетка Set-of-Mark для одного монитора.
#[derive(Debug, Clone, PartialEq)]
pub struct SetOfMarkGrid {
    pub monitor_id: u32,
    pub cols: u32,
    pub rows: u32,
    pub width: u32,
    pub height: u32,
    pub cells: Vec<MarkCell>,
}

/// Экранная точка: физические и логические координаты.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct ScreenPoint {
    pub monitor_id: u32,
    pub physical_x: f32,
    pub physical_y: f32,
    pub logical_x: f32,
    pub logical_y: f32,
    pub mark_id: Option<u32>,
}

/// Построить сетку Set-of-Mark на мониторе.
///
/// Ячейки нумеруются построчно: `start_id + row * cols + col`.
pub fn build_set_of_mark(
    monitor: &Monitor,
    cols: u32,
    rows: u32,
    start_id: u32,
) -> Result<SetOfMarkGrid, AgentError> {
    if cols == 0 || rows == 0 || cols > MAX_GRID_DIM || rows > MAX_GRID_DIM {
        return Err(AgentError::InvalidParam(format!(
            "сетка {cols}x{rows} вне диапазона 1..={MAX_GRID_DIM}"
        )));
    }
    let total = u64::from(cols) * u64::from(rows);
    if u64::from(start_id) + total - 1 > u64::from(u32::MAX) {
        return Err(AgentError::InvalidParam("переполнение mark_id".into()));
    }
    let monitor_w = monitor.width as f32;
    let monitor_h = monitor.height as f32;
    let mut cells = Vec::with_capacity((cols * rows) as usize);
    for row in 0..rows {
        let y0 = (row as f32) * monitor_h / rows as f32;
        let y1 = ((row + 1) as f32) * monitor_h / rows as f32;
        for col in 0..cols {
            let x0 = (col as f32) * monitor_w / cols as f32;
            let x1 = ((col + 1) as f32) * monitor_w / cols as f32;
            let mark_id = start_id + row * cols + col;
            cells.push(MarkCell {
                mark_id,
                row,
                col,
                rect: Rect {
                    x: x0,
                    y: y0,
                    width: x1 - x0,
                    height: y1 - y0,
                },
            });
        }
    }
    Ok(SetOfMarkGrid {
        monitor_id: monitor.id,
        cols,
        rows,
        width: monitor.width,
        height: monitor.height,
        cells,
    })
}

/// Найти ячейку по mark_id.
pub fn mark_at(grid: &SetOfMarkGrid, mark_id: u32) -> Option<&MarkCell> {
    grid.cells.iter().find(|c| c.mark_id == mark_id)
}

/// Найти ячейку, содержащую точку в локальных пикселях скриншота.
pub fn cell_for_point(grid: &SetOfMarkGrid, local_x: f32, local_y: f32) -> Option<&MarkCell> {
    grid.cells
        .iter()
        .find(|c| c.rect.contains(local_x, local_y))
}

/// Ячейка по нормализованным координатам VLM (0..=1000) — для ответов вида
/// «mark 500, 500».
pub fn grid_cell_from_normalized(
    grid: &SetOfMarkGrid,
    norm_x: f32,
    norm_y: f32,
) -> Result<&MarkCell, AgentError> {
    validate_normalized(norm_x, norm_y)?;
    let col = (((norm_x / NORMALIZED_MAX) * grid.cols as f32).floor() as u32).min(grid.cols - 1);
    let row = (((norm_y / NORMALIZED_MAX) * grid.rows as f32).floor() as u32).min(grid.rows - 1);
    grid.cells
        .iter()
        .find(|c| c.row == row && c.col == col)
        .ok_or_else(|| AgentError::InvalidCoordinates("ячейка не найдена".into()))
}

fn validate_normalized(norm_x: f32, norm_y: f32) -> Result<(), AgentError> {
    if !norm_x.is_finite() || !norm_y.is_finite() {
        return Err(AgentError::InvalidCoordinates(
            "нормализованные координаты должны быть конечными".into(),
        ));
    }
    if !(0.0..=NORMALIZED_MAX).contains(&norm_x) || !(0.0..=NORMALIZED_MAX).contains(&norm_y) {
        return Err(AgentError::InvalidCoordinates(format!(
            "координаты ({norm_x}, {norm_y}) вне 0..=1000"
        )));
    }
    Ok(())
}

fn local_to_screen(
    monitor: &Monitor,
    local_x: f32,
    local_y: f32,
    mark_id: Option<u32>,
) -> ScreenPoint {
    let physical_x = monitor.x as f32 + local_x;
    let physical_y = monitor.y as f32 + local_y;
    ScreenPoint {
        monitor_id: monitor.id,
        physical_x,
        physical_y,
        logical_x: physical_x / monitor.scale_factor,
        logical_y: physical_y / monitor.scale_factor,
        mark_id,
    }
}

/// Перевести нормализованные координаты VLM (0..=1000) в экранные
/// (физические и логические с учётом DPI и смещения монитора).
pub fn normalized_to_screen(
    monitor: &Monitor,
    norm_x: f32,
    norm_y: f32,
) -> Result<ScreenPoint, AgentError> {
    validate_normalized(norm_x, norm_y)?;
    let local_x = norm_x / NORMALIZED_MAX * monitor.width as f32;
    let local_y = norm_y / NORMALIZED_MAX * monitor.height as f32;
    Ok(local_to_screen(monitor, local_x, local_y, None))
}

/// Экранный центр ячейки Set-of-Mark на мониторе.
///
/// Ячейка хранит координаты в локальных пикселях скриншота монитора; центр
/// вне размеров монитора отклоняется.
pub fn mark_center_on_screen(
    monitor: &Monitor,
    cell: &MarkCell,
) -> Result<ScreenPoint, AgentError> {
    let (cx, cy) = cell.rect.center();
    if !cx.is_finite() || !cy.is_finite() {
        return Err(AgentError::InvalidCoordinates(
            "нечисловой центр ячейки".into(),
        ));
    }
    if cx < 0.0 || cy < 0.0 || cx > monitor.width as f32 || cy > monitor.height as f32 {
        return Err(AgentError::InvalidCoordinates(
            "центр ячейки вне монитора".into(),
        ));
    }
    Ok(local_to_screen(monitor, cx, cy, Some(cell.mark_id)))
}

/// Найти монитор по точке виртуального рабочего стола; вернуть
/// `(monitor_id, локальный_x, локальный_y)`.
pub fn point_on_monitor(
    monitors: &[Monitor],
    physical_x: f32,
    physical_y: f32,
) -> Option<(u32, f32, f32)> {
    monitors.iter().find_map(|m| {
        if m.contains(physical_x, physical_y) {
            Some((m.id, physical_x - m.x as f32, physical_y - m.y as f32))
        } else {
            None
        }
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn mon(id: u32, x: i32, y: i32, width: u32, height: u32, scale: f32) -> Monitor {
        Monitor::new(id, x, y, width, height, scale).unwrap()
    }

    #[test]
    fn monitor_validation() {
        assert!(Monitor::new(1, 0, 0, 1920, 1080, 1.0).is_ok());
        assert!(Monitor::new(1, 0, 0, 0, 1080, 1.0).is_err());
        assert!(Monitor::new(1, 0, 0, 1920, 0, 1.0).is_err());
        assert!(Monitor::new(1, 0, 0, 1920, 1080, 0.0).is_err());
        assert!(Monitor::new(1, 0, 0, 1920, 1080, f32::NAN).is_err());
    }

    #[test]
    fn grid_partitions_monitor_and_numbers_cells() {
        let m = mon(1, 0, 0, 1920, 1080, 1.0);
        let grid = build_set_of_mark(&m, 4, 3, 1).unwrap();
        assert_eq!(grid.cells.len(), 12);
        assert_eq!(grid.monitor_id, 1);
        assert_eq!((grid.cols, grid.rows), (4, 3));
        // Нумерация построчно.
        assert_eq!(grid.cells[0].mark_id, 1);
        assert_eq!(grid.cells[4].mark_id, 5);
        assert_eq!(grid.cells[11].mark_id, 12);
        assert_eq!((grid.cells[5].row, grid.cells[5].col), (1, 1));
        // Ячейки покрывают монитор без зазоров.
        assert_eq!(grid.cells[0].rect.x, 0.0);
        assert_eq!(grid.cells[0].rect.y, 0.0);
        let last = grid.cells.last().unwrap();
        assert!((last.rect.x + last.rect.width - 1920.0).abs() < 1e-3);
        assert!((last.rect.y + last.rect.height - 1080.0).abs() < 1e-3);
        assert_eq!(
            last.rect,
            Rect {
                x: 1440.0,
                y: 720.0,
                width: 480.0,
                height: 360.0
            }
        );

        let cell = mark_at(&grid, 7).unwrap();
        assert_eq!((cell.row, cell.col), (1, 2));
        assert!(mark_at(&grid, 99).is_none());
        // Попадание точки: левый верхний угол включительно, правый — нет.
        let hit = cell_for_point(&grid, 960.0, 360.0).unwrap();
        assert_eq!(hit.mark_id, 7);
        assert!(cell_for_point(&grid, 1920.0, 0.0).is_none());
        assert!(cell_for_point(&grid, 0.0, 1080.0).is_none());
    }

    #[test]
    fn grid_validation() {
        let m = mon(1, 0, 0, 100, 100, 1.0);
        assert!(build_set_of_mark(&m, 0, 2, 1).is_err());
        assert!(build_set_of_mark(&m, 2, 0, 1).is_err());
        assert!(build_set_of_mark(&m, MAX_GRID_DIM + 1, 1, 1).is_err());
        assert!(build_set_of_mark(&m, 1, MAX_GRID_DIM + 1, 1).is_err());
        assert!(build_set_of_mark(&m, 2, 2, u32::MAX).is_err());
        let grid = build_set_of_mark(&m, 2, 2, u32::MAX - 3).unwrap();
        assert_eq!(grid.cells[3].mark_id, u32::MAX);
        assert_eq!(MAX_GRID_DIM, 32);
        assert_eq!(NORMALIZED_MAX, 1000.0);
    }

    #[test]
    fn normalized_coordinates_map_to_monitor_with_dpi() {
        let m = mon(2, -2560, 0, 2560, 1440, 1.5);
        let top_left = normalized_to_screen(&m, 0.0, 0.0).unwrap();
        assert_eq!(top_left.monitor_id, 2);
        assert_eq!((top_left.physical_x, top_left.physical_y), (-2560.0, 0.0));
        assert!((top_left.logical_x - (-2560.0 / 1.5)).abs() < 1e-3);
        assert_eq!(top_left.logical_y, 0.0);
        assert_eq!(top_left.mark_id, None);

        let center = normalized_to_screen(&m, 500.0, 500.0).unwrap();
        assert_eq!((center.physical_x, center.physical_y), (-1280.0, 720.0));
        assert!((center.logical_x - (-1280.0 / 1.5)).abs() < 1e-3);
        assert!((center.logical_y - 480.0).abs() < 1e-3);

        let bottom_right = normalized_to_screen(&m, 1000.0, 1000.0).unwrap();
        assert_eq!(
            (bottom_right.physical_x, bottom_right.physical_y),
            (0.0, 1440.0)
        );
    }

    #[test]
    fn normalized_validation_and_grid_cell_lookup() {
        let m = mon(1, 0, 0, 1920, 1080, 1.0);
        assert!(normalized_to_screen(&m, -0.1, 500.0).is_err());
        assert!(normalized_to_screen(&m, 500.0, 1000.1).is_err());
        assert!(normalized_to_screen(&m, f32::NAN, 0.0).is_err());

        let grid = build_set_of_mark(&m, 4, 2, 1).unwrap();
        // Верхний левый угол → ячейка (0,0), id 1.
        assert_eq!(
            grid_cell_from_normalized(&grid, 0.0, 0.0).unwrap().mark_id,
            1
        );
        // 250 per mille при 4 колонках → col 1; 600 → row 1.
        let cell = grid_cell_from_normalized(&grid, 250.0, 600.0).unwrap();
        assert_eq!((cell.row, cell.col), (1, 1));
        assert_eq!(cell.mark_id, 6);
        // Ровно 1000 → последняя ячейка.
        assert_eq!(
            grid_cell_from_normalized(&grid, 1000.0, 1000.0)
                .unwrap()
                .mark_id,
            8
        );
        assert!(grid_cell_from_normalized(&grid, 1001.0, 0.0).is_err());
    }

    #[test]
    fn mark_center_and_multi_monitor_hit_testing() {
        let left = mon(1, -1920, 0, 1920, 1080, 1.0);
        let right = mon(2, 0, 0, 2560, 1440, 1.25);
        let grid = build_set_of_mark(&left, 2, 2, 10).unwrap();
        let cell = mark_at(&grid, 11).unwrap(); // верхняя правая четверть
        let center = mark_center_on_screen(&left, cell).unwrap();
        assert_eq!(center.mark_id, Some(11));
        // Ячейка [960..1920]x[0..540] → центр (1440, 270) + смещение -1920.
        assert_eq!((center.physical_x, center.physical_y), (-480.0, 270.0));
        assert!((center.logical_x - (-480.0)).abs() < 1e-3);
        assert!((center.logical_y - 270.0).abs() < 1e-3);

        let monitors = [left, right];
        let hit = point_on_monitor(&monitors, -100.0, 50.0).unwrap();
        assert_eq!(hit.0, 1);
        assert_eq!((hit.1, hit.2), (1820.0, 50.0));
        let hit = point_on_monitor(&monitors, 100.0, 50.0).unwrap();
        assert_eq!(hit.0, 2);
        assert_eq!((hit.1, hit.2), (100.0, 50.0));
        // Точка правее всех мониторов не найдена.
        assert!(point_on_monitor(&monitors, 2560.0, 10.0).is_none());
        assert!(point_on_monitor(&monitors, 0.0, 1440.0).is_none());

        // Ячейка вне монитора (искусственно) отклоняется.
        let bogus = MarkCell {
            mark_id: 99,
            row: 0,
            col: 0,
            rect: Rect {
                x: 1900.0,
                y: 0.0,
                width: 100.0,
                height: 100.0,
            },
        };
        assert!(mark_center_on_screen(&left, &bogus).is_err()); // центр 1950 > 1920
    }
}
