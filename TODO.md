# Open leads

Seen in the code and not reproduced: each is a lead, not a fact, until a test shows it (AGENTS.md,
"Data, not guesses"). A fixed one moves to doc/history with its test; one found to be no bug is
struck from this list with the reason. The six of 2026-11-26 were fixed on 2026-12-24.

- **single-instance.lua**: "Play in a new window" says so when mpv-single.exe cannot be started,
  not when the mpv it starts ends at once: the launcher runs detached, so nobody reads its answer.
- **gpu-toggles.lua**, a look by hand: on a real screen, switch the Quality of a FastStream film
  while Movie upscaling runs; the Upscale menu then names the chain for the new size. The
  headless test sees the shader list change, not the picture.
