//! Non-Maximum Suppression (IoU 0.4) для детекций лиц (SCRFD 640×640).

use crate::VisionError;

/// Порог IoU для NMS по умолчанию.
pub const NMS_IOU_THRESHOLD: f32 = 0.4;

/// Прямоугольник в пикселях.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct BBox {
    pub x1: f32,
    pub y1: f32,
    pub x2: f32,
    pub y2: f32,
}

impl BBox {
    /// Создать с проверкой конечности и порядка координат.
    pub fn new(x1: f32, y1: f32, x2: f32, y2: f32) -> Result<Self, VisionError> {
        if ![x1, y1, x2, y2].iter().all(|v| v.is_finite()) {
            return Err(VisionError::NonFinite);
        }
        if x2 < x1 || y2 < y1 {
            return Err(VisionError::InvalidParam(
                "bbox: x2 >= x1 и y2 >= y1 обязательны".into(),
            ));
        }
        Ok(Self { x1, y1, x2, y2 })
    }

    pub fn width(&self) -> f32 {
        (self.x2 - self.x1).max(0.0)
    }

    pub fn height(&self) -> f32 {
        (self.y2 - self.y1).max(0.0)
    }

    pub fn area(&self) -> f32 {
        self.width() * self.height()
    }

    /// Площадь пересечения.
    pub fn intersection_area(&self, other: &BBox) -> f32 {
        let ix1 = self.x1.max(other.x1);
        let iy1 = self.y1.max(other.y1);
        let ix2 = self.x2.min(other.x2);
        let iy2 = self.y2.min(other.y2);
        (ix2 - ix1).max(0.0) * (iy2 - iy1).max(0.0)
    }
}

/// Детекция с оценкой уверенности.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Detection {
    pub bbox: BBox,
    pub score: f32,
}

/// IoU двух прямоугольников (0.0 при отсутствии пересечения/нулевой площади).
pub fn iou(a: &BBox, b: &BBox) -> f32 {
    let inter = a.intersection_area(b);
    let union = a.area() + b.area() - inter;
    if union <= 0.0 {
        0.0
    } else {
        (inter / union).clamp(0.0, 1.0)
    }
}

/// Non-Maximum Suppression: сортировка по score (убывание, стабильная),
/// подавление детекций с `IoU > threshold` (строго больше).
pub fn nms(detections: &[Detection], iou_threshold: f32) -> Result<Vec<Detection>, VisionError> {
    if !iou_threshold.is_finite() || !(0.0..=1.0).contains(&iou_threshold) {
        return Err(VisionError::InvalidParam(
            "iou_threshold должен быть в 0..=1".into(),
        ));
    }
    if detections.iter().any(|d| !d.score.is_finite()) {
        return Err(VisionError::NonFinite);
    }
    let mut order: Vec<usize> = (0..detections.len()).collect();
    // Стабильная сортировка по убыванию score: при равенстве сохраняется
    // исходный порядок (детерминизм).
    order.sort_by(|a, b| detections[*b].score.total_cmp(&detections[*a].score));
    let mut kept: Vec<Detection> = Vec::new();
    'outer: for &idx in &order {
        let candidate = detections[idx];
        for k in &kept {
            if iou(&candidate.bbox, &k.bbox) > iou_threshold {
                continue 'outer;
            }
        }
        kept.push(candidate);
    }
    Ok(kept)
}

/// NMS с порогом 0.4 по умолчанию.
pub fn nms_default(detections: &[Detection]) -> Result<Vec<Detection>, VisionError> {
    nms(detections, NMS_IOU_THRESHOLD)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn bbox(x1: f32, y1: f32, x2: f32, y2: f32) -> BBox {
        BBox::new(x1, y1, x2, y2).unwrap()
    }

    fn det(x1: f32, y1: f32, x2: f32, y2: f32, score: f32) -> Detection {
        Detection {
            bbox: bbox(x1, y1, x2, y2),
            score,
        }
    }

    #[test]
    fn bbox_and_iou_geometry() {
        let a = bbox(0.0, 0.0, 10.0, 10.0);
        assert_eq!(a.area(), 100.0);
        assert_eq!(a.width(), 10.0);
        assert_eq!(a.height(), 10.0);
        assert_eq!(iou(&a, &a), 1.0);
        // Полу-перекрытие: inter=50, union=150 → 1/3.
        let b = bbox(5.0, 0.0, 15.0, 10.0);
        assert!((iou(&a, &b) - 1.0 / 3.0).abs() < 1e-5);
        // Вложенность: 25/100 = 0.25.
        let c = bbox(2.0, 2.0, 7.0, 7.0);
        assert!((iou(&a, &c) - 0.25).abs() < 1e-5);
        // Не пересекаются.
        let d = bbox(20.0, 20.0, 30.0, 30.0);
        assert_eq!(iou(&a, &d), 0.0);
        // Вырожденный прямоугольник.
        let zero = bbox(5.0, 5.0, 5.0, 5.0);
        assert_eq!(zero.area(), 0.0);
        assert_eq!(iou(&zero, &zero), 0.0);
        // Ошибки валидации.
        assert!(BBox::new(10.0, 0.0, 5.0, 10.0).is_err());
        assert!(BBox::new(0.0, 0.0, f32::NAN, 1.0).is_err());
    }

    #[test]
    fn nms_suppresses_overlaps_by_score() {
        // A и B перекрываются с IoU ~0.54 > 0.4, C далеко.
        let a = det(0.0, 0.0, 10.0, 10.0, 0.7);
        let b = det(2.0, 0.0, 12.0, 10.0, 0.9);
        let c = det(50.0, 50.0, 60.0, 60.0, 0.8);
        let kept = nms_default(&[a, b, c]).unwrap();
        assert_eq!(kept.len(), 2);
        // Первым идёт B (score 0.9), затем C (0.8); A подавлена.
        assert_eq!(kept[0], b);
        assert_eq!(kept[1], c);
    }

    #[test]
    fn nms_threshold_boundary_equal_is_kept() {
        // IoU ровно 0.4: A=[0,0,10,10], B=[4,0,14,10]? inter=60, union=140=0.428.
        // Подберём: A 10×10, B сдвиг 6 → inter=40, union=160 → 0.25.
        // Для ровно 0.4: одинаковые 10×10, B сдвиг по X на 5, но высота 8:
        // inter=5*8=40? A=100, B=80, union=140 → 0.285. Проще: два бокса
        // 10×10 и 10×10 со сдвигом 7.5 по диагонали? Возьмём 5×10 и 5×10:
        // inter = (10-d)*5, union = 100 - inter; при inter=28.571 нецелое.
        // Используем 4×5=20 и 4×5=20: inter=10, union=30 → 1/3.
        // Прямой случай: A=[0,0,10,5] (50), B=[0,0,10,?]. IoU = 0.4 при
        // B=[5,0,15,5]? inter=25, union=75 → 1/3.
        // A=[0,0,10,10] (100), B=[5,0,15,10]: 50/150=1/3.
        // A=[0,0,10,5], B=[0,0,10,2]: inter=20, union=50+20-20=50 → 0.4.
        let a = det(0.0, 0.0, 10.0, 5.0, 0.9);
        let b = det(0.0, 0.0, 10.0, 2.0, 0.8);
        assert!((iou(&a.bbox, &b.bbox) - 0.4).abs() < 1e-6);
        // Ровно порог — НЕ подавляется (подавление строго > threshold).
        let kept = nms_default(&[a, b]).unwrap();
        assert_eq!(kept.len(), 2);
        // При пороге 0.39 — подавляется.
        let kept = nms(&[a, b], 0.39).unwrap();
        assert_eq!(kept.len(), 1);
        assert_eq!(kept[0], a);
    }

    #[test]
    fn nms_equal_scores_keep_original_order() {
        let a = det(0.0, 0.0, 10.0, 10.0, 0.5);
        let b = det(1.0, 1.0, 11.0, 11.0, 0.5);
        let kept = nms_default(&[a, b]).unwrap();
        assert_eq!(kept.len(), 1);
        assert_eq!(kept[0], a);
        // Пустой вход.
        assert!(nms_default(&[]).unwrap().is_empty());
    }

    #[test]
    fn nms_validation_errors() {
        let d = det(0.0, 0.0, 1.0, 1.0, 0.5);
        assert!(nms(&[d], -0.1).is_err());
        assert!(nms(&[d], 1.1).is_err());
        assert!(nms(&[d], f32::NAN).is_err());
        let bad = Detection {
            bbox: d.bbox,
            score: f32::NAN,
        };
        assert!(matches!(nms_default(&[bad]), Err(VisionError::NonFinite)));
    }
}
