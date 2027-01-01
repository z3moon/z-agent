---
name: z-gauntlet-loop
description: >-
  Runs a "gauntlet loop" on any goal in the current session - sets a concrete
  quality bar, splits the work into small judgeable pieces, gets the user's
  approval of the judging questions, then runs a builder and separate harsh
  critics on each piece, compares blind against the bar, and loops until it
  passes at the level the user chose. Works across Claude Code, Codex, and
  Antigravity for builds, writing, code, research, or design.
  Triggers on "/z-gauntlet-loop", "$z-gauntlet-loop", "gauntlet loop",
  "gauntlet this", "loop until it beats X".
---

# Gauntlet Loop

The user gives a goal. You collect their choices, prepare the bar and the judging questions, get the questions approved, and then run the loop. All of it happens in the current session. Do not write a prompt for the user to paste, and do not ask whether to run it here.

On Windows in Git Bash, append `.cmd` to commands under `~/.config/z-agent/bin/`.

## Flow

1. **Read the goal & detect installed CLIs.** One-line restatement in your head, not on screen. Run `~/.config/z-agent/bin/z-gauntlet detect` to see which CLIs (`agy`, `claude`, `codex`) are installed on this machine.
2. **Collect choices using the host's structured Ask UI (two calls).**
   - Always use the host's native interactive question tool: `AskUserQuestion` (Claude Code), `ask_question` (Antigravity), or `request_user_input` (Codex). Each question passed to these tools must include **at least two options** because the UI's built-in `Other` entry does not count toward the schema minimum. Only fall back to numbered plain-text questions if the tool is unavailable in the current mode (for example, Codex Default mode without `default_mode_request_user_input`).
   - Include only the questions that apply in the first call (up to 4 questions; if a host limits a call to 3, split it):
     - **Quality bar** *(omit if the user already supplied a concrete reference)*: single-select with **2 or 3 named, fetchable, comparable candidate bars**, one line each.
     - **Critic models** *(omit if only 1 CLI is installed)*:
       - On hosts with multi-select Ask UI (`AskUserQuestion` in Claude Code, `ask_question` in Antigravity): use **multi-select checkboxes** (`multiSelect: true` / `is_multi_select: true`) listing every installed CLI (`agy`, `claude`, `codex`), putting the current tool first with `(Recommended)`. Require at least 1 model selected; if the user submits none, re-ask until at least 1 is chosen.
       - On hosts with single-select-only Ask UI (`request_user_input` in Codex, 2-3 options): offer practical single-select presets built from the detected CLIs - e.g. `Current tool only (Recommended)`, `Current + cross-model (e.g. codex,claude)`, and `All installed CLIs (e.g. agy,claude,codex)` (users can choose Other to specify any comma-separated subset).
     - **Critics per model**: single-select for how many blind critics to spawn **per enabled critic model for each judging question** every round (`3 - clear majority, 2 of 3 (Recommended)`, `1 - fast, but one wrong vote decides`, `5 - high-confidence panel (3 of 5)`). Rely on the host Ask UI's built-in final `Other` / free-text option for custom counts (do not duplicate `"Other"` in `options` on hosts that add it automatically; in plain-text fallback, list `4) Custom count` as the last option).
     - For a game or 3D goal, say in the critic count question that the final scene is judged on two questions, which doubles its critic calls.
     - **Max rounds**: single-select (`Unlimited - until our work passes (Recommended)`, `3 rounds`, `5 rounds`; users can pick Other for any custom cap). Never emit `--max-rounds` unless the user explicitly selects a capped option.
   - **Second call (always):** ask these together, because both decide when a round passes:
     - **Pass level**: single-select. Each critic always picks the better candidate and also says how far the loser falls short (`none`, `small`, `large`). The pass level decides which votes count for us:
       - `Must win` - only votes that pick ours count, and we need more than half
       - `A tie is enough (Recommended)` - votes for the reference that found no real gap count too, and half is enough. With an odd number of critics this is nearly the same as `Must win`, because critics rarely call two different works equal
       - `Close is enough (about 90%)` - votes for the reference whose gap shows only side by side count too, and half is enough. Usually the quickest to finish
     - **Win rule** *(omit if only 1 critic model was checked)*: single-select. Each judging question is counted on its own:
       - `Overall majority (Recommended)` - count the votes of all critics together (simpler and faster, e.g. 4 of 6 when we must win)
       - `Per-model majority` - reach the required votes within every selected critic model (stricter, catches blind spots that one model misses). With `Must win` or `A tie is enough` this can take many rounds, so say so in the option
3. **Prepare the run.** Wait until the user has answered every question above. Then follow steps 1 to 4 of [Running the loop](#running-the-loop). Say first that the user's next decision comes in a few minutes, after the critic models have reviewed the judging questions, unless the reference turns out to be unusable.
4. **Get the judging questions approved, then run.** Follow the rest of [Running the loop](#running-the-loop). No builder starts before the user approves.

## The bar is the whole trick

Everything else in a gauntlet loop is scaffolding. The loop only produces quality if the thing it compares against is real.

A bar has to pass three tests:

- **Named.** A specific thing, not a category. "Stripe's pricing page" works. "Award-winning SaaS sites" does not.
- **Fetchable.** The critic can actually get it - screenshot the live page, read the published piece, run the binary, open the repo, watch the footage. If the agent cannot obtain it, it will hallucinate the comparison.
- **Comparable.** Both can sit side by side and a judge can pick one. If you cannot imagine the A/B, it is not a bar. Match medium, scope, length, and completeness (apples-to-apples): compare prose against prose and visuals against visuals (never strip artwork from a comic, video, or UI page to pit raw captions against prose), and never cut an incomplete setup fragment out of a longer narrative or pit a short overview against a full explanation. For UI or games, match viewport/resolution and scene state.

Bars by goal type:

| Goal | Bar that works |
|---|---|
| Website, app, UI | The live site of a specific best-in-class product, screenshotted at the same viewport |
| Game, 3D, visual | Real footage or screenshots from a named shipped title |
| Writing | A specific published piece by a named author or publication, same length and format |
| Code, tooling | A named repo's implementation, plus its benchmark or test suite as the measurable half |
| Research, analysis | A named analyst report or a paper's methods section, judged on rigour and coverage |
| Deck, doc, deliverable | A real artifact from a firm known for it, same page count |

When you propose bars, prefer the hardest one the agent can genuinely reach. A bar that is too easy makes the loop exit on round one.

If the goal has a measurable half (load time, token cost, benchmark score, word count, pass rate), name it alongside the reference. Taste plus a number beats taste alone.

## Running the loop

1. **Allocate the run directory.** Run `~/.config/z-agent/bin/z-gauntlet init`, adding `--workdir <project>` only when the deliverable belongs in that project. It creates a run directory under `~/.local/state/z-agent/gauntlet/` and prints JSON with `run_dir`, `spec_path`, `bar_dir`, `progress_html`, `progress_url`, `stop_file`, and `workdir` (`out/` in the run directory by default). Never create a new directory elsewhere for the deliverable.
2. **Fetch the real bar first.** Save the actual reference files under `bar_dir` (text, screenshots at matched viewports/resolutions, code/benchmarks). Never synthesize a summary in place of the real bar. Before running, verify that each bar file matches the deliverable's medium and stands on its own at the same scope, length, and completeness (never strip images from a comic/page to compare captions against prose).
3. **Write `spec.json` at `spec_path`.** Break the goal into the smallest pieces that can be improved and judged on their own. Do not read `z-gauntlet` source or run `check` first; use this exact schema (`workdir` comes from `init`, and `artifact_path` is relative to it):
   ```json
   {
     "goal": "<overall goal>",
     "workdir": "<workdir from init>",
     "pieces": [
       {
         "id": "piece-1",
         "title": "<short piece title>",
         "instructions": "<minimal goal and constraints only; no checklist or architecture>",
         "artifact_path": "piece-1.txt",
         "bar_path": "<bar_dir from init>/piece-1.txt",
         "artifact_type": "text",
         "capture_cmd": null,
         "check_cmd": null,
         "measurable_bar": null,
         "judge_criteria": "<topic-neutral blind judging question>"
       }
     ]
   }
   ```
   - Set `"artifact_type": "image"` for screenshots/visuals (with optional `"capture_cmd"` to render and save `artifact_path`), and match image file extensions between `artifact_path` and `bar_path` when possible.
   - Keep architecture, file layout, and stack out of `"instructions"` unless the user demanded them. Name a tool only if the goal needs it (image generation, a browser, a deploy target).
   - `"measurable_bar"` is builder-only and never sent to blind critics.
   - The builder starts in `workdir`, so give absolute paths in `"instructions"` for any project files it must read elsewhere.
   - After inspecting the fetched bar, set `"judge_criteria"` of every piece to a short judging question naming 2-3 concrete, transferable craft qualities the bar demonstrates that fit the goal (avoid generic "better overall" phrasing and bar-specific layout or style tells), keeping it topic-neutral when the bar covers a different subject or brand so the blind critic cannot identify which candidate matches the goal.
   - `"judge_criteria"` can also be a list of questions. Each one gets its own critic panel, and the piece wins only by winning all of them in the same round, so critic calls grow with the number of questions. Use one question unless the bar has qualities that hide each other, such as detail and lighting in a game scene.
   - For games and 3D, follow [Games and 3D](#games-and-3d).
   - Omit optional keys or leave them `null` if unused.
4. **Have the critic models review the judging question once.** Run this with the same `--critic` list as the runner command, then edit `"judge_criteria"` in `spec.json`:
   ```bash
   ~/.config/z-agent/bin/z-gauntlet review-criteria <spec_path> --critic <csv>
   ```
   - It prints each model's issues as JSON after a few minutes, or longer with many pieces and questions, so allow for that in the shell timeout.
   - Apply an issue only when at least two models raise the same problem. If only one model was asked or replied, apply the ones you agree with. If all fail, keep the draft.
   - Fix wording only. Keep the qualities you took from the bar, weigh them equally unless the user said otherwise, keep the question topic-neutral, and do not review again after editing.
5. **Ask the user to approve the judging questions.** Show the final question of every piece word for word, with a short explanation in the user's language, and say what the review changed. Then ask one question for all pieces with the structured Ask UI from [Flow](#flow) and wait for the answer.
   - Say that the builder runs without permission prompts once it starts (see step 6), so the user can ask for `--no-yolo` now.
   - Repeat a one-sentence summary of each question inside the Ask UI, because the user may see only the dialog.
   - Offer `Start with these questions (Recommended)` and one or two concrete changes that fit this goal, such as an issue that only one model raised or a different weight. The user can type any other change as free text.
   - If a change would let critics tell which candidate is ours, say so and suggest neutral wording.
   - After a change, edit `spec.json`, show the new wording, and ask again. Start only when the user picks the start option or clearly says to start. No answer is not approval.
   - If they want a different question after the start, `touch <stop_file>`, wait until the runner exits, edit `spec.json`, get the new wording approved, and run it again. Tell them that every piece starts over at round 1, even one that has already won.
6. **Run the deterministic runner.** Use the current tool as the builder and the flags from the user's answers:
   ```bash
   ~/.config/z-agent/bin/z-gauntlet run <spec_path> --builder <tool> --critic <csv> --critics <N> --pass-level beat|match|near [--win-rule overall|per-model] [--max-rounds <M>]
   ```
   - `--pass-level` is `beat` for `Must win`, `match` for `A tie is enough`, and `near` for `Close is enough`. Without it the runner uses `beat`.
   - Add `--win-rule` only with 2 or more critic models, and `--max-rounds` or `--max-minutes` only if the user set a limit.
   - By default, the builder runs with each CLI's yolo flag (`claude --dangerously-skip-permissions`, `codex exec --dangerously-bypass-approvals-and-sandbox`, `agy --dangerously-skip-permissions`) while critics stay read-only and sandboxed, and run without the user's global instructions. Pass `--no-yolo` if the user wants restricted builder permissions (for example, with untrusted reference bars).
   - If a run ends before it passes (usage limit, reboot, STOP, round cap), repeat the same command with `--resume`. It continues after the last round, keeps the history on the progress page, and skips pieces that already won. It refuses when the judging questions, the reference, the critic tools or their count, the win rule, or the pass level changed, because those votes cannot be compared, and when a piece with earlier rounds is missing from the spec. Keep the same critic models too, since it does not check them. `--builder` may change, for example when one tool hit its limit. `--max-rounds` counts from the resume.
   - Each builder call may run for 30 minutes. Raise `--builder-timeout <seconds>` when one round needs longer, such as a large 3D scene.
7. **Surface the live progress page.** At run start and again in your final summary, print the exact `progress_url` (`file:///...`) from `z-gauntlet init` (or the URL on the `Progress page:` line from `z-gauntlet run`) as plain text on its own line without Markdown links, backticks, relative paths (such as `.gauntlet/progress.html`), or short link labels, so it stays clickable and browser copy-pasteable across Claude Code, Codex, and Antigravity. Tell the user they can stop anytime with Ctrl-C or `touch <stop_file>`.
8. **Hand over the output.** In the final summary, give the full path from the `Output directory:` line of `z-gauntlet run`. If the runner says the directory gets deleted, tell the user and offer to copy all of it where they want. The progress page shows the judging questions, the reference, and a history of every round with the version judged, what the builder changed, and every critic's vote. Those copies are in `rounds/` in the run directory and get deleted with it after 10 newer runs, even when the deliverable is in a project, so offer to copy them too. Name the pass level and give the actual votes. When a piece passed at `match` or `near` without most votes picking ours, say that it came close to the reference, not that it won.

## Games and 3D

The goal is met when the scene the player sees matches or beats the reference image, so judge frames captured in the running game. A Blender viewport or a generated image proves nothing until the asset is in the game.

- **End on the whole scene.** Asset pieces (a weapon, a wall, foliage) come first and compare a close in-game shot with the matching crop of the reference, if that crop is sharp enough. The last piece compares the full frame with the full reference. Winning every asset piece does not win the scene.
- **Match the shot.** Use the same kind of place, art style, time of day, camera distance, and resolution as the reference, with no HUD. Otherwise critics vote for the scene they like. Never swap out a reference the user gave without asking.
- **Use a sharp reference.** Look at the image before the run. A blurry or enlarged crop has already lost the detail that the critics compare, so even a flawed model can win in round one. Crop a reference for an asset piece only if the prop stays sharp at the captured size. Otherwise ask the user for a screenshot in which the prop fills the frame, or judge that prop only as part of the whole scene.
- **Fix the capture.** Write the `capture_cmd` script before the run with a set camera, resolution, and quality settings, and tell the builder in `instructions` that this script writes `artifact_path` and must not be changed. Take one frame and quit, because an engine left running slows the machine and the next rounds.
- **Ask two questions about the whole scene.** Asked one mixed question, critics often pick the plainer image because fog and light shafts hide detail. Asked only about light, they miss blurry textures. Start from these two and swap in qualities the reference shows. An asset piece usually needs only the first one, without the qualities its crop cannot show, such as distance haze:
  ```json
  "judge_criteria": [
    "Judge only rendering quality as visible in the image. Weigh equally: (1) geometry, meaning how detailed and complete shapes, edges and foliage are; (2) surfaces, meaning how sharp and convincing textures and materials are; (3) light, meaning how convincingly light sources, shadows, light scattering and distance haze behave and affect the surfaces around them. Fog, light shafts, glow or darkness that hide detail are not a weakness when they follow from the light sources and distance in the scene. They are a weakness when they lie over the whole image as a uniform veil. Ignore the subject, characters, poses, small object placement, framing, image size and art style. In biggest_gap, name the region of the losing image that shows its most serious weakness and what is wrong there.",
    "Judge only rendering quality as visible in the image. Weigh equally: (1) light sources, meaning whether the sun, sky, lamps and windows visibly light the surfaces around them and shine through thin materials; (2) depth, meaning whether haze and light scattering build up with distance and separate near, middle and far layers; (3) shadow, meaning whether shadows and occlusion give forms volume. Detail hidden by haze, glow or darkness is not a weakness when it follows from the light sources and distance in the scene. It is a weakness when a uniform veil lies over the whole image. Ignore the subject, characters, poses, small object placement, framing, image size and art style. In biggest_gap, name the region of the losing image that shows its most serious weakness and what is wrong there."
  ]
  ```
- **Pick the tool by the symptom.** Critics name what looks wrong, not the cause. Missing solid shape needs a mesh (Blender). Flat pixels such as sprites and texture maps can come from image generation. For everything else, check shaders, lighting, and engine settings first.
- **Measure what a picture cannot show.** Put frame time, polygon count, or output resolution in `check_cmd`. Still images do not cover motion such as animation, water, or flicker, so say in the final summary that motion was not judged.

## What breaks a gauntlet loop

- **A vague bar.** The critic invents a comparison and approves everything. Most common failure by far.
- **A strawman bar.** Cutting an incomplete fragment out of a longer piece or comparing mismatched lengths/scopes hands the builder a fake round-one win.
- **The builder judging its own work.** The critic must be a separate agent with fresh context. It should not know how hard the builder tried.
- **A soft critic.** The runner already asks for a harsh A or B pick, so keep tone and scores out of `judge_criteria`. Scores out of 10 drift upward every round.
- **Named exit after N rounds.** The exit is passing the comparison at the level the user chose, or the user stopping the run. Never add a round count unless the user explicitly chooses one.
- **Over-specifying.** Every extra instruction is one fewer decision the agent makes with its own judgment. Minimal wins.
