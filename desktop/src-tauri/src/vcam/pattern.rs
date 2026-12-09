//! Padrão sintético NV12 (gradiente que anda com `seq`), usado até a fonte de
//! quadros reais ser ligada (F4-T05/T06).

pub fn fill_pattern(buf: &mut Vec<u8>, w: u32, h: u32, seq: u64) {
    let (wu, hu) = (w as usize, h as usize);
    buf.reserve(wu * hu * 3 / 2);
    let shift = (seq % 256) as usize;
    for y in 0..hu {
        for x in 0..wu {
            buf.push((16 + ((x + y + shift) % 220)) as u8);
        }
    }
    for y in 0..hu / 2 {
        for x in 0..wu / 2 {
            buf.push((64 + (x + shift) % 128) as u8);
            buf.push((64 + (y + shift) % 128) as u8);
        }
    }
}
