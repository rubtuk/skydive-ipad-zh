            _ = &mut launches => unreachable!("launch worker never completes"),
            _ = orientation_timer.tick(), if has_emitted_video_access_unit => {
                let current = match stage(INPUT_TIMEOUT, orientation_state_failed(),
                    orientation.current_orientation()).await {
                    Ok(value) => value,
                    Err(error) => break 'stream Err(error),
                };
                let dimensions = crate::png::PngDimensions {
                    width: video.geometry.pixel_width,
                    height: video.geometry.pixel_height,
                };
                let reported = effective_orientation(&current.orientation, &current.non_flat_orientation)
                    .ok().map(|value| value as u32);
                let same = reported == Some(video.geometry.orientation) && video.last_configuration_revision != 0;
                if !same { stable = FrameStability::default(); }
                let ready = same && stable.accept(dimensions, &previous, &current);
                sky_frame(dimensions, &previous, &current, ready, CaptureSource::Video);
                previous = current;
                if ready && !input_enabled {
                    if let Err(error) = emitter.display_geometry(video.geometry) { break 'stream Err(error); }
                    controls.enable_input();
                    if let Err(error) = emitter.input_ready() { break 'stream Err(error); }
                    input_enabled = true;
                } else if !ready && input_enabled {
                    input_enabled = false;
                    controls.suspend_input();
                    if let Err(error) = emitter.input_suspended() { break 'stream Err(error); }
                    if let Err(error) = release_all_inputs_bounded(
                        &mut cleanup, &mut universal_hid, keyboard_service_id, &mut indigo_hid,
                    ).await { break 'stream Err(error); }
                }
            }
