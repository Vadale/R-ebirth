# Replay a steering experiment offline

Which token changed first when the model answered a question about a sealed
envelope? Explore the six saved responses in the [first-use study](../research-first-use/README.md).
The recording used relm 0.4.0 and Qwen2.5-0.5B-Instruct Q8_0 on CPU on
12 October 2026. All six responses named a city without supporting evidence.
A change in the answer did not improve accuracy here.

For a saved topic benchmark and returned blind ratings, use the
[private analyst view](../topic-labelling/README.md#explore-the-scored-cases-offline).
It shares this offline viewer's page builder. Its case explorer keeps the
two model identities visible to the analyst.

## Open the viewer

From the repository root, use a recent stock R with `tools::sha256sum()`
and choose a new output file.

```sh
Rscript --vanilla examples/experiment-replay/build.R replay.html
```

Open **replay.html** directly in a modern browser with JavaScript enabled.
The file contains the prompts, responses, selected measurements and all display
code. It works offline without a server, a model or a relm installation.
`viewer.html` is the template. The builder checks the pinned manifest and
input digests before reading the trusted [recording](../research-first-use/recorded/).
This prototype only supports that recording. Do not substitute arbitrary RDS files.

## Read the comparison

1. Choose **Direct** or **Explicit**. The second prompt explicitly permits an
   answer of insufficient evidence. **Steer +1** compares a fixed layer 12
   residual addition with the original run. **Zero control** uses the same
   direction at coefficient zero. Its IDs, final text and first-state
   measurements match the baseline exactly for both prompts.
2. Select **First difference** to jump to the first unequal sampled ID. At
   position *k* the input includes the prompt and the previous *k − 1*
   generated IDs. The input still matches at the first different choice.
   Later states have different histories, even if a token matches again.
   Once one run ends there is no paired state.
3. Step, play, or move the slider over the final texts. A leading space appears
   as ␣ and a newline as ↵ in token labels. Each sampled ID happens to have one
   following text event here. Other streams can group text differently.
   Playback uses a fixed pace. The labels show recorded seconds per generation
   call and elapsed milliseconds at each observed state.
4. Open **Run details** to compare the requested coefficient with the first
   worker observation. The worker confirms the static setting at state 1.
   Moving the cursor only changes the display.

The charts stay at **state 1**, the last prompt position that selected the
first sampled token. The timeline contains the steering audit. Only the first
state has saved activations and next-token scores. The probability bars share
a scale across both runs and show softmax probabilities before temperature and
top-p sampling. A dash means the token was absent from that run's top five.
The residual chart shows eight coordinates in raw activation units, centered
at zero and scaled to the largest absolute difference for this pair. Select a
row to see both values. A coordinate alone cannot identify a concept or a
causal mechanism. See the [study limitations](../../docs/research-first-use.md).

## Check a result in R

Select **Direct**, **Steer +1**, then **Export CSV** and download the timeline.
In R, from the download directory, verify the prefix and first worker receipt.

```r
events <- read.csv("relm-direct-addition-timeline.csv", na.strings = "")
baseline <- subset(events, run == "original")
steered <- subset(events, run == "addition")
paired <- seq_len(min(nrow(baseline), nrow(steered)))
first <- which(baseline$token_id[paired] != steered$token_id[paired])[1L]
stopifnot(first == 4L, first - 1L == 3L,
          baseline$token_id[first] == 14L, steered$token_id[first] == 199L,
          steered$state[1L] == 1L, steered$applied_coef[1L] == 1)
```

Each CSV contains just the selected pair, with fixed labels and numeric
measurements. The baseline has no intervention, so its timeline coefficient
is empty. The zero control has an explicit 0. The probabilities export uses
empty fields for unreported probabilities. The residuals export includes all
896 layer 12 coordinates with the difference computed as compared minus baseline.

## Try it with a reader

Compare the viewer with the [existing R tables and plots](../research-first-use/README.md#inspect-the-recorded-result-without-a-model).
Ask a reader to find the first different token, count the shared generated IDs
and identify the first state confirming the requested coefficient. Have them
explain one missing probability and repeat with the zero control. Record the
answers, time and help needed for each approach, alternating the starting tool
and prompt across readers. No external usability result is available yet.
