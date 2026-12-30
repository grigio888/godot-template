---
name: godot-video-capture
description: >
  Records a Godot scene to MP4 by capturing rendered frames in a real window and encoding them with ffmpeg.
  Use when the user asks for a video, clip, replay or walkthrough of gameplay or an animation pass.
  Not for AI-generated video (`generate_video`), browser tab recording, or single stills.
---

# Godot video capture

Capture frames from a real Godot window, then encode them. Headless mode has no view texture, so a window is required.

## Workflow

1. Write a `SceneTree` capture helper. Set the window size, instantiate the scene, set its config, add it to `root`, and call its `boot()` if it has one.
2. Drive the scene through its own state, not wall-clock sleeps. Loop on `process_frame` until a state flag reaches the goal (for example `events_seen >= 4`), with a hard frame cap so a broken run cannot hang.
3. On each frame call `root.get_texture().get_image()` and save to a private temp directory. Use `image.save_jpg(path, 0.88)`.
4. Record the wall time around the run. Set ffmpeg's framerate to `frames / wall_seconds`; use 120 fps when the exact rate is unavailable and smooth playback matters more than exact duration.
5. Encode with:
   ```bash
   FRAME_DIR=/absolute/private/frame/dir
   ffmpeg -y -framerate 120 -i "$FRAME_DIR/frame_%05d.jpg" \
     -c:v libx264 -preset medium -crf 22 -pix_fmt yuv420p \
     -movflags +faststart screenshots/<name>.mp4
   ```
6. Verify with `ffprobe -v error -show_entries format=duration,size -of default=nw=1 <file>`. Extract a few frames with `ffmpeg -ss <t> -i <file> -frames:v 1 <png>` and read the PNGs; the model cannot consume video directly.
7. Commit the helper script only. The MP4 is a local capture artifact: never stage or commit it; keep it covered by `.gitignore`. To show the clip in chat, attach manually.

## Gotchas

- `Image.save_jpg` quality is a float in `0.0..1.0`. Passing `88` fails with `Couldn't set jpg quality` and an empty image.
- Clear the frame directory before a run; stale frames produce a longer, duplicated clip.
- Frame capture slows the engine loop. Measure wall time instead of assuming 60 fps.
- Use a fresh output filename for each chat attachment.
- A scene that ends early (before all expected events) still produces a valid clip; assert the captured state in the helper output.
- Leaked RID/ObjectDB warnings at exit are normal for these one-shot helpers and do not affect the video.
