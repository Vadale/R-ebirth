# Compare local models on topic labels

Use two local Qwen GGUFs to label the same groups of documents, inspect the evidence each answer cites, and prepare a blinded comparison. The four supplied groups are hand-written examples. The last group deliberately combines an unrelated clock notice and a choir notice.

## Check the design before loading either model

From this directory, run the preflight with stock R and `tools::sha256sum`.

```sh
Rscript --vanilla preflight.R cases.csv
```

The preflight checks the CSV layout, IDs, document lengths and group assignments. It counts cases and distinct groups in each split, then budgets two primary calls per pair and three extra calls if there is a development case. It cannot verify group independence, whether a corpus has already been used, or whether the formatted prompts fit the model context.

The supplied example needs 11 calls and has no held-out groups. With complete judgments the interval requires at least eight independent held-out groups. With 13 groups even unanimous wins give a lower bound of 0.247. At 14 groups that best-case bound reaches 0.274, just above the 0.25 threshold. This is a feasibility limit. Study power also depends on the underlying effect and variation. The script allows descriptive studies and reports missing splits. Invalid inputs stop both the preflight and generation.

## Run the example

From this directory, use R with `tools::sha256sum` and an installed relm with structured generation. Only `run.R` requires jsonlite 2.0.0 to read model responses. Install that version in the R library you use for this example. The scoring script runs with stock R. Set `CURRENT_GGUF` to the registered Qwen2.5 0.5B Instruct Q8_0 and `CHALLENGER_GGUF` to the registered Qwen2.5 1.5B Instruct Q4_K_M. The script checks their SHA-256 values against relm's registry. Each output directory must be new and have an existing parent. The commands below keep local records under the repository's ignored `notes/` directory.

```sh
mkdir -p notes
Rscript run.R cases.csv "$CURRENT_GGUF" "$CHALLENGER_GGUF" notes/study
Rscript review.R notes/study notes/review
Rscript compare-models.R notes/study "$CURRENT_GGUF" "$CHALLENGER_GGUF" notes/diagnostics
Rscript replay.R notes/replay
```

Open `notes/review/report.md` for the decision and `notes/review/attempts.csv` for the answers and failure reasons. `notes/diagnostics/next-token.csv` compares the two models' eight highest-ranked next tokens for up to two raw development inputs. It checks input token IDs, observed last positions and shared output pieces. A missing probability means that the token fell outside one top-eight list. `notes/diagnostics/layer-profile.csv` summarizes the residual RMS within each model at layers 1 and 12. The two hidden widths differ.

The [earlier recorded steering experiment](../research-first-use/README.md) can be replayed independently with relm and no GGUF. `notes/replay/replay.md` shows the first divergent token, the preceding shared prefix and the first state recording the static coefficient. It also reports four PCA scores from the recorded construction traces. These data come from a different experiment and relm version. Only open trusted RDS files.

## What is measured

The topic study uses CPU inference, one model at a time, with a 512-token context, greedy sampling, seed 3107 and a 96-token answer limit. Cases specify topic memberships up front. To construct your own topics first, see the [topic modelling vignette](../../rebirth/vignettes/topics-without-python.qmd). Record how you collected, preprocessed and grouped your documents when substituting a corpus.

The schema allows either document ID or the empty string. An empty label plus an empty reference requests human review. The report counts a nonempty label with an allowed ID as `cited`. The reviewer checks whether that document actually supports a topic shared by both records. Errors and invalid combinations remain in the denominator. The raw attempts retain partial output bytes when relm returns them. On the supplied mixed case, check whether a label covering only the clock answers the question.

The run directory keeps the exact prompts and schemas, sampling arguments, model pins and actual handle metadata, R/package versions, native library hash, per-call elapsed times and each model's token IDs for the user text. Chat formatting and its special tokens are applied inside relm. These token lists cover the user text only. Keep the GGUFs stable while running. The example verifies their hashes before inference and after use. Actual CPU thread count, full formatted chat token histories and peak process memory are unavailable from these records.

For the first development case, the smaller model also generates a fresh repeat, a zero-coefficient control and a unit-coefficient result. The static direction is constructed from two separate pairs of concrete and vague labels using unit-normalized mean residual differences at layer 12. Its values, raw construction traces and three control outputs are saved. The contrast is exploratory. The construction traces were collected in separate forward passes.

## Rate a pair

The analyst keeps the run directory and the answer key. Each run draws its own left/right assignment before inference. The study ID binds the sheet to the frozen protocol, cases, both models' records, answers and controls. The readers reject incomplete runs or files that have changed since completion. Use the original scoring files for each run.

Give the reviewer only `notes/review/blind-review.csv`. Import the columns as text. For each pair, read both records and mark `left`, `right`, `tie` or `insufficient` in the `choice` column. Prefer the specific shared label supported by the cited document. On unrelated records prefer a justified abstention. Equal quality earns a tie. Use insufficient when the material does not support a judgment. Identical answers can receive a tie or insufficient evidence. Only a cited answer or an abstention can win. Leave the other columns intact. Save the rated sheet under a new name and score it with the following command.

```sh
Rscript review.R notes/study notes/scored notes/rated.csv
```

The scored directory retains the choices in case order. The analyst's `paired-scores.csv` reveals the assignment and the score per pair. Blank and insufficient judgments have missing scores. The [model-free regression checks](../../tests/topic-labelling/check-review.R) exercise these rules with synthetic cases.

## Render the analyst report

Use `report.R` with the same arguments as `review.R` and a fresh output directory. It runs the original scorer against the trusted study and produces the usual private files plus an aggregate `summary/` directory. Omit the ratings argument for an unscored report. Neither step loads a model. Rendering requires the Quarto CLI with its R engine (knitr and rmarkdown).

```sh
Rscript --vanilla report.R notes/study notes/analysis notes/rated.csv
quarto render notes/analysis/summary/report.qmd
```

Open `notes/analysis/summary/report.html` offline. It shows the held-out comparison, all primary attempts by outcome, call times, development controls and recorded model settings. The R script also writes `decision.csv` and `performance.csv` in the summary directory. Render the generated Quarto file alongside its matching `summary.rds`. The template in this example directory has no study attached.

Only give the reviewer the blind sheet. The report identifies both models. Inspect any aggregate files you choose to share. Keep the parent directory private because it contains documents, responses and the assignment key.

## Interpret the decision

For a real decision, assign whole independent groups to development, validation or untouched held-out evaluation in advance. Use `heldout` for the latter in the CSV. Freeze the cases, scoring script, budget and choice of models before inference. The example accepts at most 64 cases and two primary calls per case. One development case adds three control calls. The supplied data have zero held-out groups and always yield **insufficient evidence**. For additional runs, use a fresh directory and preserve earlier attempts.

The illustrative decision rule gives the challenger +1 for a win, 0 for a tie and −1 for a loss. It averages within groups first. With at least eight independent held-out groups and all their judgments available, it computes a conservative two-sided 95% Hoeffding interval for the mean group score. Switching requires a lower bound above 0.25, at least 90% structurally admissible challenger answers or abstentions, and median challenger call time at most 30 seconds. Retain the current setup when it meets those resource and validity limits and the challenger fails them or its upper bound is at most 0.25. Otherwise the decision is insufficient evidence. These thresholds are example choices. Set thresholds appropriate to your workload before running a new study. CPU timings apply to the measured host.
