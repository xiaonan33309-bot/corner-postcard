# Models over the air

The app reads `manifest.json` from the newest release of the support repository when it is opened (at most every six
hours). `packs` offers new files; `settings` changes the numbers of what an iPhone has already, without a download.

```json
{"schema": 1,
 "packs": [{"id": "animeturbo", "version": 4, "interface": 3, "minAppBuild": 45, "params": {"portrait": 1}, "files": []}],
 "settings": [{"id": "animeturbo", "version": 4, "testersOnly": true, "params": {"contrast": 1.05}}]}
```

In `settings`, `version`, `minAppBuild` and `testersOnly` are optional. All matching entries apply, later ones win, and
taking an entry out puts the old numbers back. Numbers outside the limits are brought within them.

| Parameter | Packs | Meaning (default; limits) |
| --- | --- | --- |
| `off` | all | 1 stops using the downloaded files and keeps them (0) |
| `appStore` | animeturbo, animeportrait | 1 offers the pack outside TestFlight too (0) |
| `chips` | anime, animeturbo, animeportrait, sharpen, message | Chips in the order to try, one digit each: 2 all, 1 processor and graphics, 3 processor and Neural Engine, 0 processor (21). Only the first is used for anime, sharpen and message |
| `minimumMemoryGB` | all | RAM an iPhone needs; 5 for 6 GB iPhones, 7 for 8 GB ones (7 for the two large ones; 3 to 64) |
| `minimumSystem` | all | Oldest iOS (18 for the two large ones) |
| `minimumFreeMB` | animeturbo, animeportrait | Memory that must be free to prepare the pack (4 x its size, at most 2660) |
| `darkLuma`, `targetLuma`, `minimumGamma` | anime, animeturbo | Brightening of dark photos (0.22, 0.28, 0.45) |
| `contrast`, `saturation`, `brightness` | anime, animeturbo | Tone of the finished drawing (1, 1, 0; 0.5 to 1.5, 0 to 2, -0.3 to 0.3) |
| `sharpen` | anime, animeturbo | 0 leaves out the sharpening model (1) |
| `topPad`, `workingLongEdge` | anime | Mirrored rows and drawing size (160, 1024) |
| `longSide`, `overlap` | animeturbo | Canvas and overlap of the tiles; the tile size is read from the model (1024, a quarter of the tile) |
| `overview`, `coarse` | animeturbo | How much of the overview's broad colours the tiles take, and how broad (1, 32) |
| `portrait` | animeturbo | 1: the model draws portraits (0) |
| `portraitChips` | animeturbo | As `chips`, for the portrait function of an interface 2 pack (21) |
| `portraitFaces`, `portraitMinimumSide` | animeturbo, animeportrait | Most faces redrawn, and the smallest square (4, 192) |
| `portraitSpread`, `portraitDrop` | animeturbo, animeportrait | Size and height of the square around a face (2.4, 0.25) |
| `portraitStrength`, `portraitMaxLighter` | animeturbo, animeportrait | How much of the redrawn face shows, and how much lighter it may be (1, 40) |
| `portraitMaxStretch` | animeturbo, animeportrait | Redrawn faces go onto the finished picture at their drawn size when that stretches them no more than this (1.6); 0 turns it off |
| `temperature`, `topP`, `repetitionPenalty` | message | How freely the default message is written (0.8, 0.9, 1.3) |
| `guidance`, `plausibility` | message | Lean away from what the model writes for a plain grey photo (0.5; 0 = off) among characters at least this likely (0.1) |
| `drafts` | message | Most drafts written per photo before the first usable one is taken; the first clean one wins (6, 1-12) |

Numbers for the preparation (`minimumFreeMB`, `chips` of a large pack that is not installed yet) belong in the pack.

An app update is needed for a model with other inputs or outputs than the app knows (ModelCatalog.swift), a new kind
of model, a new step in the drawing, and anything on the screens.

`make_stand_ins.py` writes the small models that ModelPackTests installs and draws with.
