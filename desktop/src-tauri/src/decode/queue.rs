use std::collections::VecDeque;

const DEFAULT_CAPACITY: usize = 10;

/// Fila limitada de quadros decodificados; não sincronizada por design.
/// O consumidor que a compartilhar entre tasks deve protegê-la com um lock.
#[derive(Debug)]
pub struct FrameQueue<T> {
    frames: VecDeque<(T, bool)>,
    capacity: usize,
    dropped: u64,
}

impl<T> Default for FrameQueue<T> {
    fn default() -> Self {
        Self::with_capacity(DEFAULT_CAPACITY)
    }
}

impl<T> FrameQueue<T> {
    pub fn with_capacity(capacity: usize) -> Self {
        Self {
            frames: VecDeque::with_capacity(capacity.max(1)),
            capacity: capacity.max(1),
            dropped: 0,
        }
    }

    /// Retorna `false` se um quadro de entrada não-chave foi descartado.
    /// Quando há pressão, remove primeiro o quadro antigo não-chave mais
    /// próximo da frente. Se só houver keyframes, protege-os contra delta;
    /// novo keyframe substitui o mais antigo para recuperar atualidade.
    pub fn push(&mut self, frame: T, keyframe: bool) -> bool {
        if self.frames.len() == self.capacity {
            if let Some(index) = self.frames.iter().position(|(_, key)| !key) {
                self.frames.remove(index);
            } else if keyframe {
                self.frames.pop_front();
            } else {
                self.dropped = self.dropped.saturating_add(1);
                return false;
            }
            self.dropped = self.dropped.saturating_add(1);
        }
        self.frames.push_back((frame, keyframe));
        true
    }

    pub fn pop(&mut self) -> Option<T> {
        self.frames.pop_front().map(|(frame, _)| frame)
    }

    pub fn len(&self) -> usize {
        self.frames.len()
    }

    pub fn is_empty(&self) -> bool {
        self.frames.is_empty()
    }

    pub fn dropped_frames(&self) -> u64 {
        self.dropped
    }
}
