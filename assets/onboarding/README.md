# Just Ask sample

`JustAsk.swift` plays these local files. The Send button reveals an example, not a live agent request. The sample never goes into the library.

- `svalbard.mp4`: 6 s, silent, 720 × 1280 at 30 fps. The fictional presenter is the first frame of the shipped `styles/Field Notes/preview.mp4`, animated locally with face and head movement. The last pose matches the first for looping.
- `svalbard-edit.mp4`: the same 180 frames with paper captions, followed by a map from 6 s to 9.8 s. The map uses Natural Earth 1:50m land polygons (public domain) and marks Tromsø and Longyearbyen. The lettering uses Courier Prime and Caveat Brush from Field Notes.
- Each matching JPEG is a still at 1.22 s. Keep the two movie names, their posters, `SamplePart.map.start` and the duration in the clip label together when replacing them.

To try it again, use Help → Show Welcome Again. To render the cards from source, create an output directory, then run `TAKES_ONBOARDING=/path/to/output ./test.sh --filter OnboardingShots --no-parallel`.
