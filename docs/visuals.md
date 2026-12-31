# Local 3D visuals

Start Skyfall with **More → Visual Answers** enabled. Speak or type a
request such as “Find a picture of a sailboat near a lighthouse.” Watch
the first subject form, then add another detail or change your mind. You
can click through the card. The timeline and progress come from Skyfall.

## Install the optional pack

The usual Skyfall installer supplies Gemma separately. Its sketches,
equation renderer, globe, clocks and workflow illustrations work without
the optional pack. The pack adds learned shapes for physical subjects. It
runs on Apple silicon using Metal and macOS Vision. It shares memory and
GPU time with other apps.

1. Read the [model terms and credits](../THIRD_PARTY_NOTICES.md#optional-local-3d-models).
   The models have different terms, including OpenRAIL++ for SDXS.
2. Stop Skyfall from the menu bar. Use a local Python 3 environment with
   NumPy 2 installed. Allow about 6 GB of temporary free disk space.
3. From this checkout run the following command.

```sh
python3 -B Tools/prepare_points.py
```

The tool downloads about 3.55 GB from pinned Hugging Face revisions using
HTTPS. It verifies the inputs, converts the numeric tensors and checks
the resulting pack. The CLIP input uses a byte range. The TripoSR converter
reads only the expected numeric ZIP members and never unpickles the
checkpoint. Temporary downloads are released at the end. The app never
runs the preparation tool.

For offline preparation, put the exact files listed in
[`SOURCES`](../Tools/prepare_points.py) in a directory under the listed
names. Pass the directory as `--inputs /path/to/prepared-inputs`.
Use `--output /path/to/staging` to produce the pack in another directory.

Start Skyfall again. The helper looks for one regular file at
`~/Library/Application Support/Skyfall/models/sculpture-1.bin` (1,767,072,560
bytes). It checks the expected length and SHA-256 before reading any weights.
You can stop the app and move that file out of the models folder to go back
to the standard visuals. Leave the rest of the folder intact. Stopping the
app releases the engines and preserves their files. The production app
does not need Python or a network connection for these pictures.

## What happens during a request

- The microphone and action engine get a head start. Skyfall waits until
  listening begins, then allows 650 ms before warming the visual models.
  If a request arrives earlier, rendering can start right away. Stopping
  Skyfall cancels the warmup.

- The drawing worker uses the words already heard, local linguistic tags
  and word vectors. It estimates how closely a noun resembles a physical
  object or an abstract task. A spreadsheet about prices can stay a table,
  while a comparison of two bikes can show the bikes. This estimate only
  guides the picture. It can send a provisional noun for reconstruction
  while a separate Gemma helper works on a scene description. For a
  likely physical object, the shape helper can start during the short
  pause that lets the last syllable settle. The existing picture stays
  visible until the new subject is confirmed. A following word can
  confirm it early. A revised guess can replace the pending shape.
  This overlap applies only to pictures. It grants no permission to
  perform an action.
- Gemma names a subject, its setting, a moving part, its motion and a
  camera path. Only bounded drawing data is interpreted. Captions are
  checked against the request. Camera motion follows an arc around one
  coordinate system and settles. Reduce Motion shows the settled pose.
- With the pack installed, a second helper runs the CLIP text encoder
  and a single SDXS step. Vision isolates the generated subject. Depth
  Anything V2 Small supplies a temporary depth surface. TripoSR then
  predicts three feature planes. A 64 × 64 × 64 volume yields a surface
  with 4,096 sampled points, each carrying position, color and a normal.
  The helper aligns the two views and recovers fine detail on the facing
  surface where the depth agrees with the reconstructed volume. The
  renderer matches early points to the new surface and shades them from
  the current viewing direction.
- Another grounded subject can arrive later. It shares the stage, camera,
  lighting and depth test. Large compositions share a drawing budget.
  The worker prioritizes the primary subject, cancels obsolete work between
  inference stages and never has an unbounded queue of utterances.
- The panel can retain a single image for a long task. A stable change in
  the performed activity can reopen the picture. Revisiting a stage can
  reuse its geometry. Elapsed time and percentage updates alone never ask
  a model for a new scene. When the current task moves between a web
  page, a spreadsheet and a document, the subject can travel with it.
  Idle helpers exit after 45 seconds. Under memory pressure the app can
  release them earlier.
- A sketch without the pack can use Gemma-generated paths. Mathematical
  drawings use bounded equations. Neither path accepts executable model
  output. Only the main assistant controls applications.

## Limits

The helper sees no screenshots, microphone samples or app contents. It
can follow work inside another app or virtual machine only to the extent
that Skyfall reports the relevant stage. See [privacy and controls](privacy.md).

These models infer geometry from a generated view. The back of an object,
small details, lettering, proportions and movement can be wrong. Moving
parts use approximate regions of the point cloud. An illustration of a
circuit, chart or report is decorative. Inspect actual work in the target
app. A visible picture never confirms that a step succeeded.

Cold starts include model validation and graph compilation. A first point
surface, a complete volume and an executed desktop action have different
timings. See [testing](testing.md) for the checks that distinguish them.
