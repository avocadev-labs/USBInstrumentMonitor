# Analog Rytm MKII pad LEDs — measured reference

Source: `~/Downloads/IMG_7465.MOV` (34.6 s, 1080×1920, filmed 2026-10-31). Frames pulled every 0.5 s with
AVFoundation; colour = mean of pixels with saturation > 0.55 and brightness 0.55–0.98 (camera clips pad centres,
so these are the glow/edge colours, not the saturated core).

## Measured colours (use these as the shared constants)

| Role | Hue | sRGB | Seen at |
|---|---|---|---|
| Turquoise (CHRO, SCNE long-press) | 160° | `#00DDB6` all 12 pads; `#20B297` single pad | 28–31 s; 6–11 s |
| Hardware green (MUTE, PERF edit) | 120° | `#0AD92A` | 12–20 s |
| PERF press pink/magenta | 300–320° | `#DB58A3` … `#F266C9` | 2.5–4.0 s, gone at 4.5 s |
| Played pad red | 0° | `#C64533` / `#A93730` | 24 s, 32–34 s |
| SCNE active scene blue | — | NOT in this clip | needs another video/photo |

Turquoise and green are clearly different hues (160° vs 120°); never draw one with the other's constant.
Unlit pads are cream rubber (no LED), not dark grey.

## Behaviour observed (user description + clip)

- CHRO: all 12 pads turquoise in the clip = the middle octave (36–47). Lower/higher octaves are dark blue, violet,
  yellow per the manual (7.1.3); those three are not filmed yet.
- SCNE: one blue pad = active scene. Long press → pads turn the CHRO turquoise; this is a Scene submode, not CHRO,
  and not a scene activation. In the clip the long-press view shows one pad bright, neighbours faintly lit.
- PERF: all pads unlit; held pad pink while pressed, unlit on release. Long press on the PERF control → edit mode,
  pads use the MUTE green.
- MUTE: green. Which of muted/unmuted is lit is still unverified — v60 assumes lit = unmuted.

## Not yet established

- Blue scene colour; exact long-press threshold (PERF press in the clip lasted ~1.5 s without entering edit mode,
  so the edit long-press is on the mode key, not the pad).
- Whether the faint neighbour glow in SCNE long-press means "scenes with assignments".
