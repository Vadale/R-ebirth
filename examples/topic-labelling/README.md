# Compare local models on topic labels

Use two local Qwen GGUFs to label the same groups of documents, inspect the evidence each answer cites, and prepare a blinded comparison. The four supplied groups are hand-written examples. The last group deliberately combines an unrelated clock notice and a choir notice.

## Check the design before loading either model

From this directory, run the preflight with stock R and `tools::sha256sum`.

```sh
Rscript --vanilla preflight.R cases.csv
```

The preflight checks the CSV layout, IDs, document lengths and group assignments. It counts cases and distinct groups in each split, then budgets two primary calls per pair and three extra calls if there is a development case. It cannot verify group independence, whether a corpus has already been used, or whether the formatted prompts fit the model context.

The supplied example needs 11 calls and has no held-out groups. With complete judgments the interval requires at least eight independent held-out groups. With 13 groups even unanimous wins give a lower bound of 0.247. At 14 groups that best-case bound reaches 0.274, just above the 0.25 threshold. This is a feasibility limit. Study power also depends on the underlying effect and variation. The script allows descriptive studies and reports missing splits. Invalid inputs stop both the preflight and generation.

## Freeze a custom benchmark before inference

Copy [benchmark.csv](benchmark.csv) and edit its single data row. The original
file matches the defaults for a direct run with just a cases CSV. For example,
change `max_calls` to 11 to admit the four example pairs and three controls.
Lowering it to 10 rejects that plan before any model is opened.

```sh
mkdir -p notes
cp benchmark.csv notes/settings.csv
# Edit notes/settings.csv before continuing.
Rscript --vanilla preflight.R cases.csv notes/settings.csv notes/plan
Rscript --vanilla preflight.R notes/plan
```

Use the header in the supplied order. Enter plain unsigned decimal numbers
with a period and no percent sign. Integer fields accept digits only.

| Column | Meaning and limits for this recipe |
| --- | --- |
| `current`, `challenger` | Use each Qwen alias from the example once. Swap them to reverse the comparison. Supply the GGUFs in the resulting order. |
| `temperature`, `top_p` | Shared sampling settings. Temperature ranges from 0 (greedy) to 2. Top-p must be above 0 and at most 1. |
| `seed`, `max_tokens` | Integer seed from 0 to 2147483647 and answer limit from 1 to 511. The formatted prompt and answer must still fit 512 tokens. |
| `min_gain` | Minimum useful challenger gain from 0 inclusive to 1 exclusive. The lower confidence bound must exceed this value. |
| `min_valid` | Minimum fraction of structurally admissible answers, greater than 0 and at most 1. |
| `max_median_seconds` | Positive ceiling on the held-out median call time per arm. This is a decision criterion, not a timeout. |
| `max_calls` | Integer generation budget from 1 to 131. This includes all primary and development control calls. Separate diagnostic passes are outside the budget. |

Keep the new plan directory private. It contains the input documents.
The plan SHA-256 covers both CSVs and the recipe scripts and schema. Keep
the printed ID with your study notes. A changed plan or recipe fails the
check. Start a new plan for edits. This checksum detects changes to trusted
local files. It cannot certify independence or previous use of the cases.

When ready for inference, substitute `notes/plan` for `cases.csv` in the
`run.R` command below. The run freezes the settings in its own protocol.
Review, Quarto and the analyst viewer use that record. Editing the original
settings CSV cannot change the results of a completed study. Keep the
original recipe with every study. For studies made with the preceding
[fixed-rule recipe](https://github.com/Vadale/R-ebirth/tree/3dbcc086b9e1fdbf2e6a3fd9a6f79c0a22607d9e/examples/topic-labelling),
use that revision for scoring and replay. A different scorer is rejected.

## Run the example

From this directory, use R with `tools::sha256sum` and an installed relm with structured generation. Only `run.R` requires jsonlite 2.0.0 to read model responses. Install that version in the R library you use for this example. The scoring script runs with stock R. For the default order, set `CURRENT_GGUF` to the registered Qwen2.5 0.5B Instruct Q8_0 and `CHALLENGER_GGUF` to the registered Qwen2.5 1.5B Instruct Q4_K_M. The script checks their SHA-256 values against relm's registry. Each output directory must be new and have an existing parent. The commands below keep local records under the repository's ignored `notes/` directory.

```sh
mkdir -p notes
Rscript run.R cases.csv "$CURRENT_GGUF" "$CHALLENGER_GGUF" notes/study
Rscript review.R notes/study notes/review
Rscript compare-models.R notes/study "$CURRENT_GGUF" "$CHALLENGER_GGUF" notes/diagnostics
Rscript replay.R notes/replay
```

Open `notes/review/report.md` for the decision and `notes/review/attempts.csv` for the answers and failure reasons.

## Compare two quantizations of the same model

How much does quantization change the next-token distribution when the
prompt stays fixed? [compare-quantizations.R](compare-quantizations.R)
takes six short synthetic prefixes, independently of any topic study.
It loads one Qwen2.5-0.5B-Instruct at a time on CPU, with one requested thread
and a 512-token context. Each observation is at the last raw input position.
There is no chat template, sampling, steering or generated history.

Use local copies of [Q8_0 and Q4_K_M from the same official revision](https://huggingface.co/Qwen/Qwen2.5-0.5B-Instruct-GGUF/tree/9217f5db79a29953eb74d5343926648285ec7e67).
The second file is the **0.5B** Q4_K_M (491,400,032 bytes). The 1.5B model
used in the topic benchmark has different weights and geometry. No download
runs automatically. For the full comparison, use a relm build that handles
NUL bytes in `llm_logits()` ([PR #110](https://github.com/Vadale/R-ebirth/pull/110)).
From this directory, run

```sh
mkdir -p notes
Rscript --vanilla compare-quantizations.R \
  /path/to/qwen2.5-0.5b-instruct-q8_0.gguf \
  /path/to/qwen2.5-0.5b-instruct-q4_k_m.gguf notes/quantizations --full
```

Omit `--full` for the original top-eight comparison, including on earlier
builds. Choose a fresh output directory with an existing parent.

The two pinned GGUFs
have byte-identical tokenizer metadata, including vocabulary, merges and
special-token settings. Their file digests bind this check to that specific
pair. The script checks both hashes before loading and after inference,
verifies model geometry and raw text round trips, then matches whole input
sequences by ID and piece. It requires identical repeated top-eight rows
within each model. Keep the models and installed library unchanged during
the run. No activation coordinates are compared.

With `--full`, the script also reads all 151,936 probabilities twice per
prefix and model, one vocabulary at a time. It checks every ID occurs once,
the probabilities sum to one, the first eight rows match the short query
and the repeated probabilities agree exactly. It aligns by 1-based token ID.
Ranks can change and different tokens can have the same display text.

### Reading the results

In `comparison.csv`, read the leading pieces, their probabilities and the
number of shared IDs alongside the bounds on total variation (TV). A leading
space is part of the token. In `tokens.csv` and `next-token.pdf`, current
(circle) is Q8_0 and challenger (triangle) is Q4_K_M. The signed difference
is Q4_K_M minus Q8_0. A missing rank or probability means the ID lies outside
that top eight. Only shared IDs contribute to the mean absolute gap.
`alignment.rds` preserves inputs, settings, both observations and hashes.
Check for a final `STATUS` file before using the outputs.

With `--full`, `comparison.csv` gains `tv_exact`. The top-eight table and
plot keep their original scope. To reproduce the full distance for the music
prefix from the saved ID-ordered vectors, run the following in R.

```r
run <- readRDS("notes/quantizations/alignment.rds")
p <- run$Q8_0$probabilities$music
q <- run$Q4_K_M$probabilities$music
sum(abs(p - q)) / 2
```

TV is half the sum of absolute probability differences across the full
vocabulary. Each top eight keeps the full softmax denominator. For the lower
bound, sum the positive excess from one head over the other. When a token
is absent from the other head, its probability there cannot exceed that
head's eighth probability. Use that ceiling and take the larger of the two
directional sums. For the upper bound, subtract the sum of the smaller
probabilities on shared IDs from one. These are deterministic bounds.
The full comparison stops if the measured distance falls outside those
bounds by more than 1e-10.

In one Linux CPU run with relm 0.6.4.9000, the six prefixes gave the following
results. Token text is shown without the initial space. The bounds are rounded
outward to three decimal places. Full TV is rounded to six decimal places.

| Prefix | Q8_0 | Q4_K_M | Shared IDs | Top-eight TV bounds | Full TV |
|---|---|---|---:|---:|---:|
| The train is delayed at the railway | station | station | 6 | 0.086–0.176 | 0.096318 |
| Readers can borrow books from the | library | library | 7 | 0.009–0.099 | 0.021882 |
| Forecast: wind, rain and | snow | snow | 7 | 0.086–0.665 | 0.133632 |
| Solar panels on the roof produce | a | a | 8 | 0.054–0.439 | 0.084717 |
| Piano, violin and cello are | three | the | 6 | 0.116–0.543 | 0.135830 |
| At the farmers' market we bought fresh | produce | produce | 7 | 0.071–0.351 | 0.101727 |

For the solar prefix, all eight IDs were shared. The full comparison still
measured a shift of about 8.5% of the probability mass between token IDs.
For the music prefix, the probability of “ three” fell from 17.1% to 10.5%
while “ the” rose from 12.8% to 13.4%. The repeated observations matched
within each model. These measurements describe this file pair and build.
They cannot rank answer quality, predict later continuations, or isolate
weight rounding from differences in the kernels used for each format.

## Inspect development inputs

`compare-models.R` asks how the residual stream evolves with depth in each model and whether the two models agree on the likely next token. It reads `text_a` from the first two development cases (or one if only one is available). It runs separate forward passes on the raw text without the topic prompt, chat template, schema or steering. It never uses validation or held-out cases.

Open the following files under `notes/diagnostics/`.

| File | How to read it |
| --- | --- |
| `diagnostics.pdf` and `layer-dynamics.csv` | Each model has its own column and scales. For the last input token, follow the residual RMS at layers 1, 6, 12, 18 and the final block. L2 distance and cosine similarity refer to the previous **sampled** layer. The first comparison and cosine for a zero vector are unavailable. |
| `layer-profile.csv` | The original two-layer RMS table for layers 1 and 12. |
| `next-token.pdf` and `next-token.csv` | Compare the top eight predictions by token ID. A single marker means the other rank and probability are unknown. Differences are challenger minus current for shared IDs only. |
| `token-agreement.csv` | Check whether the first choices match, count shared candidates and compare the total probability mass of each top eight. The mean absolute probability gap covers shared IDs only and is missing when there are none. Each probability uses the full vocabulary denominator. |

PCA centers each residual coordinate across the five sampled layers, separately for each input and model. The plot reports each component's share of total variance. Missing axes have no measurable variation. Axis signs can flip. The models have different widths (896 and 1,536), depths and quantizations. Compare prediction behavior on the aligned inputs. Subtracting neurons or PCA scores across these models would have no justified interpretation. This experiment cannot isolate the effect of quantization or establish label quality.

The script checks file hashes, handle settings, input round trips, complete raw token IDs and pieces, observed last positions and shared candidate pieces. These checks cover the inputs and token IDs seen here. They do not prove global tokenizer equivalence. Keep `alignment.rds` private because it contains input text. It records the study ID, model identities, source and output hashes for this separate diagnostic run. A complete directory has a `STATUS` file with the SHA-256 of that record.

## Inspect a recorded intervention

The [earlier recorded steering experiment](../research-first-use/README.md) can be replayed independently with relm and no GGUF. `notes/replay/replay.md` shows the first divergent token, the preceding shared prefix and the first state recording the static coefficient. It also reports four PCA scores from the recorded construction traces. These data come from a different experiment and relm version. Only open trusted RDS files.

Open `notes/replay/coordinate-changes.pdf` to see baseline and steered residuals at the first matched state of each recorded prompt. The CSV lists the eight largest absolute shifts with signed differences and source positions. The script uses `llm_compare()` and requires aligned histories. A large shift at the intervention site describes the applied change. It cannot identify a causal mechanism or explain a later selected token on its own.

## What is measured

The default topic study uses CPU inference, one model at a time, with a 512-token context, greedy sampling, seed 3107 and a 96-token answer limit. Cases specify topic memberships up front. To construct your own topics first, see the [topic modelling vignette](../../rebirth/vignettes/topics-without-python.qmd). Record how you collected, preprocessed and grouped your documents when substituting a corpus.

The schema allows either document ID or the empty string. An empty label plus an empty reference requests human review. The report counts a nonempty label with an allowed ID as `cited`. The reviewer checks whether that document actually supports a topic shared by both records. Errors and invalid combinations remain in the denominator. The raw attempts retain partial output bytes when relm returns them. On the supplied mixed case, check whether a label covering only the clock answers the question.

The run directory keeps the exact prompts and schemas, sampling arguments, model pins and actual handle metadata, R/package versions, native library hash, per-call elapsed times and each model's token IDs for the user text. Chat formatting and its special tokens are applied inside relm. These token lists cover the user text only. Keep the GGUFs stable while running. The example verifies their hashes before inference and after use. Actual CPU thread count, full formatted chat token histories and peak process memory are unavailable from these records.

For the first development case, the current model also generates a fresh repeat, a zero-coefficient control and a unit-coefficient result. The static direction is constructed from two separate pairs of concrete and vague labels using unit-normalized mean residual differences at layer 12. Its values, raw construction traces and three control outputs are saved. The contrast is exploratory. The construction traces were collected in separate forward passes.

## Rate a pair

The analyst keeps the run directory and the answer key. Each run draws its own left/right assignment before inference. The study ID binds the sheet to the frozen protocol, cases, both models' records, answers and controls. The readers reject incomplete runs or files that have changed since completion. Use the original scoring files for each run.

### Review offline in a browser

The analyst keeps the run directory, report and assignment key private. Give the
reviewer the original `notes/review/blind-review.csv` and a trusted copy of
[blind-review.html](blind-review.html). The sheet contains the source documents
and answers. Check that sharing them is permitted and that their content and
identifiers do not disclose the assignments.

1. Open the saved HTML file directly in a modern browser with JavaScript enabled.
   The four practice cases are fictional. Their choices cannot be exported.
2. Select **Open CSV** and choose the sheet. A is the left answer and B is the
   right answer for that case. The page preserves the original random order.
   Compare each answer with both documents and check the cited source.
3. Choose A, B, **Tie** or **Insufficient evidence**. Prefer the most specific
   shared label supported by its source. For unrelated documents, prefer a
   justified abstention. Identical answers cannot win against one another.
   Failed or invalid answers cannot win. A tie means equal quality. Insufficient
   evidence counts as reviewed but has no numeric score.
4. Use **Clear choice** to leave a case open. **Next unrated** skips reviewed
   cases. **Export CSV** downloads every row, including unfinished ones. Check
   the download before closing. Reopen a partial export to resume at the first
   unrated case. Return the final CSV only to the analyst.

The page has no server, model, automatic storage or network requests. It accepts
the quoted UTF-8 CSV produced by this recipe or its own exports, up to 64 cases
and 1 MiB including space for all choices. Keep the CSV as text. Spreadsheet
software can change identifiers or
interpret document text as formulas. The browser checks the sheet layout and
choices. The analyst's original `review.R` checks the returned contents against
the frozen study and computes the scores.

### Score the returned CSV

The manual CSV workflow also works. Import all columns as text and edit only
`choice` using `left`, `right`, `tie`, `insufficient` or an empty field. Save a
separate file. For either workflow, replace `notes/rated.csv` with that file's
path in the following command.

```sh
Rscript review.R notes/study notes/scored notes/rated.csv
```

The scored directory retains the choices in case order. The analyst's `paired-scores.csv` reveals the assignment and the score per pair. Blank and insufficient judgments have missing scores. The [model-free regression checks](../../tests/topic-labelling/check-review.R) exercise these rules with synthetic cases.

## Explore the scored cases offline

**Analyst only.** The interactive viewer reveals which model wrote each answer.
Keep the HTML and its CSV exports private. Give reviewers only the original
blind sheet and [blind review tool](blind-review.html).

From this example directory, run [view.R](view.R) with a trusted saved study,
a new output directory and, optionally, the CSV returned by the reviewer.

```sh
Rscript --vanilla view.R notes/study notes/explorer notes/rated.csv
```

Open `notes/explorer/topics.html` in a browser with JavaScript enabled.
The builder uses stock R and the [offline replay viewer](../experiment-replay/README.md).
It runs the original scorer and report preparation, so it checks the study,
assignment and returned sheet before showing results. The aggregate Quarto
files remain in `summary/`. The interactive page includes the source documents,
cited answers, settings, judgments and model identities. It runs locally
without a model, Quarto, a server or external requests.

- **Case explorer** shows the recorded A/B assignment, choice, status and
  time per call. Filter by split, differing answers, errors, abstentions or
  rating. A blank choice is unrated. Insufficient evidence is a judgment
  without a score. A tie scores zero. The top panels stay fixed as you filter.
- **Held-out decision** comes directly from the frozen R scoring rule.
  Primary call counts and time summaries cover all splits. Only held-out
  groups enter the decision. **Study details** includes the held-out
  validity counts and median times for each model.
- **Export CSV** downloads just the filtered rows with their original
  one-based row numbers, study ID, rating source and file digest, assignments, outcomes and
  scores. This private analysis table omits document text and labels.
  Use the reviewer's original CSV for scoring.
- On the first development case, compare the repeat, zero and unit controls
  with the current model's baseline. The table compares response text.
  It cannot establish that an intervention improved label quality.

Omit the last argument to inspect an unrated run. The viewer labels an
imported CSV as supplied ratings without identifying the rater. For a test
with simulated choices, set `RELM_SIMULATED_RATINGS=1` for that command.
This marks both the page and the filtered export. Use a new directory each time.

### Include saved diagnostics

If you already have the [diagnostic run](#inspect-development-inputs) for
this study, point to its trusted local directory for that invocation.

```sh
RELM_TOPIC_DIAGNOSTICS=notes/diagnostics Rscript --vanilla view.R notes/study notes/with-layers notes/rated.csv
```

The builder verifies the alignment record, study and model identities, native
library digest, source files, raw inputs, matched IDs and both displayed
tables. Keep the original scripts with the study. A changed or mismatched
record stops the build. Only recorded development inputs have this panel.
It shows within-model residual RMS and top-eight token overlap from separate
raw-text forward passes. These observations cannot explain which label won.
Use only trusted RDS files. Checksums detect changed data and mixed studies.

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

The default decision rule gives the challenger +1 for a win, 0 for a tie and −1 for a loss. It averages within groups first. With at least eight independent held-out groups and all their judgments available, it computes a conservative two-sided 95% Hoeffding interval for the mean group score. Switching requires a lower bound above 0.25, at least 90% structurally admissible challenger answers or abstentions, and median challenger call time at most 30 seconds. Retain the current setup when it meets those resource and validity limits and the challenger fails them or its upper bound is at most 0.25. Otherwise the decision is insufficient evidence. The custom profile replaces these three thresholds. The 95% interval, eight-group minimum and blind rating rubric stay fixed. Select settings before running a new study. CPU timings apply to the measured host.
