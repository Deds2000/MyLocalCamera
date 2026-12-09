use std::collections::VecDeque;

use desktop_lib::decode::{DecodedFrame, H264Decoder};
use lc_testkit::annexb::{is_idr, split_access_units};

use super::{configured_decoder, first_dimensions, fixture};

pub(super) fn compare_hardware_and_software() {
    let data = fixture("hd30.h264");
    let ranges = split_access_units(&data);
    assert_eq!(ranges.len(), 300, "IT-3.04 requires the complete fixture");
    let access_unit_limit = std::env::var("LOCALCAMERA_IT_304_DIAGNOSTIC_AUS")
        .ok()
        .and_then(|value| value.parse::<usize>().ok())
        .unwrap_or(ranges.len())
        .min(ranges.len());
    let diagnostic_mode = std::env::var_os("LOCALCAMERA_IT_304_DIAGNOSTIC_AUS").is_some();
    assert!(access_unit_limit > 0, "at least one AU is required");
    let (width, height) = first_dimensions(&data, &ranges);
    let mut software = configured_decoder(width, height);
    let mut hardware = H264Decoder::new(true).expect("hardware decoder construction");
    hardware
        .configure(width, height, 30)
        .expect("configure preferred hardware decoder");
    assert!(
        hardware.is_hardware_active(),
        "GPU MFT must be used, not fallback"
    );

    let mut software_frames = VecDeque::new();
    let mut hardware_frames = VecDeque::new();
    let mut compared = 0;
    let mut mean_luma_diff = 0.0;
    for (index, range) in ranges.iter().take(access_unit_limit).enumerate() {
        let au = &data[range.clone()];
        if diagnostic_mode {
            eprintln!("IT-3.04 AU {}: software send", index + 1);
        }
        let software_output = software
            .send(au, is_idr(au), index as u64 * 33_333)
            .expect("software decode");
        if diagnostic_mode {
            eprintln!("IT-3.04 AU {}: software done; hardware send", index + 1);
        }
        let pts_us = index as u64 * 33_333;
        if diagnostic_mode {
            eprintln!(
                "IT-3.04 hardware.send.call.begin au_index={} pts_us={pts_us}",
                index + 1
            );
        }
        let hardware_result = hardware.send(au, is_idr(au), pts_us);
        if diagnostic_mode {
            eprintln!(
                "IT-3.04 hardware.send.call.returned au_index={} pts_us={pts_us}",
                index + 1
            );
        }
        let hardware_output = hardware_result.expect("hardware decode");
        if let Some(frame) = software_output {
            software_frames.push_back(frame);
        }
        if let Some(frame) = hardware_output {
            hardware_frames.push_back(frame);
        }
        compare_ready_frames(
            &mut software_frames,
            &mut hardware_frames,
            &mut compared,
            &mut mean_luma_diff,
        );
        if (index + 1) % 10 == 0 {
            eprintln!(
                "IT-3.04 GPU/software progress: {}/{} AUs",
                index + 1,
                access_unit_limit
            );
        }
    }
    software_frames.extend(software.flush().expect("flush software decoder"));
    hardware_frames.extend(hardware.flush().expect("flush hardware decoder"));
    compare_ready_frames(
        &mut software_frames,
        &mut hardware_frames,
        &mut compared,
        &mut mean_luma_diff,
    );

    assert!(software_frames.is_empty(), "uncompared software frames");
    assert!(hardware_frames.is_empty(), "uncompared hardware frames");
    assert_eq!(compared, access_unit_limit);
    mean_luma_diff /= compared as f64;
    eprintln!(
        "IT-3.04 compared={compared}/{} mean_luma_diff={mean_luma_diff:.6}/255",
        ranges.len()
    );
    if access_unit_limit < ranges.len() {
        eprintln!("DIAGNOSTIC ONLY: partial comparison does not approve IT-3.04");
    }
    assert!(
        mean_luma_diff <= 2.0,
        "mean luma difference {mean_luma_diff:.4}/255"
    );
}

fn compare_ready_frames(
    software: &mut VecDeque<DecodedFrame>,
    hardware: &mut VecDeque<DecodedFrame>,
    compared: &mut usize,
    mean_luma_diff: &mut f64,
) {
    while !software.is_empty() && !hardware.is_empty() {
        let sw = software.pop_front().expect("software frame was checked");
        let hw = hardware.pop_front().expect("hardware frame was checked");
        assert_eq!(sw.pts_us, hw.pts_us, "frame PTS must match");
        assert_eq!((sw.width, sw.height), (hw.width, hw.height));
        let luma_len = sw.width as usize * sw.height as usize;
        let difference = sw.data[..luma_len]
            .iter()
            .zip(&hw.data[..luma_len])
            .map(|(left, right)| left.abs_diff(*right) as f64)
            .sum::<f64>()
            / luma_len as f64;
        *mean_luma_diff += difference;
        *compared += 1;
    }
}

fn frame(pts_us: u64, luma: u8) -> DecodedFrame {
    DecodedFrame {
        data: vec![luma, luma, luma, luma, 128, 128],
        width: 2,
        height: 2,
        pts_us,
        keyframe: false,
    }
}

#[test]
fn comparison_preserves_software_frame_when_hardware_is_late() {
    let mut software = VecDeque::from([frame(0, 10)]);
    let mut hardware = VecDeque::new();
    compare_ready_frames(&mut software, &mut hardware, &mut 0, &mut 0.0);
    assert_eq!(
        software.len(),
        1,
        "unmatched software frame must be retained"
    );
}

#[test]
fn comparison_preserves_hardware_frame_when_software_is_late() {
    let mut software = VecDeque::new();
    let mut hardware = VecDeque::from([frame(0, 10)]);
    compare_ready_frames(&mut software, &mut hardware, &mut 0, &mut 0.0);
    assert_eq!(
        hardware.len(),
        1,
        "unmatched hardware frame must be retained"
    );
}

#[test]
#[should_panic(expected = "frame PTS must match")]
fn comparison_rejects_mismatched_pts() {
    let mut software = VecDeque::from([frame(0, 10)]);
    let mut hardware = VecDeque::from([frame(33_333, 10)]);
    compare_ready_frames(&mut software, &mut hardware, &mut 0, &mut 0.0);
}

#[test]
fn comparison_counts_pairs_and_keeps_the_unmatched_tail() {
    let mut software = VecDeque::from([frame(0, 10), frame(33_333, 20), frame(66_666, 30)]);
    let mut hardware = VecDeque::from([frame(0, 12), frame(33_333, 21)]);
    let mut compared = 0;
    let mut difference = 0.0;
    compare_ready_frames(&mut software, &mut hardware, &mut compared, &mut difference);
    assert_eq!(compared, 2);
    assert_eq!(difference, 3.0);
    assert_eq!(software.front().map(|frame| frame.pts_us), Some(66_666));
    assert!(hardware.is_empty());
}
