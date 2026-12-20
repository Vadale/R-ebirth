\name{llm_chat}
\alias{llm_chat}
\title{Continue a Qwen2.5 conversation}
\usage{
llm_chat(m, prompt, system, history = NULL, max_tokens = 256L)
}
\arguments{
\item{m}{An unmodified CPU \code{\link[=llm]{llm()}} text handle for a registered Qwen2.5
Instruct GGUF (0.5B Q8_0 or 1.5B Q4_K_M).}

\item{prompt}{One nonblank user message.}

\item{system}{One explicit nonblank system message, unchanged across turns.}

\item{history}{\code{NULL} for the first turn or the previous result's \code{history}.}

\item{max_tokens}{Positive whole number of tokens reserved for the reply.}
}
\value{
A list with \code{text}, \code{finish_reason} and \code{history}. Only \code{"stop"}
appends a completed pair. With \code{"length"} or \code{"context_full"}, text is
provisional and the input history is returned unchanged.
}
\description{
Generate one reply synchronously. Each call recomputes the complete
transcript with greedy decoding and the model's own chat template.
}
\details{
Use plain text without \code{<|} control markers. The transcript limit
is 64 KiB including one separator per message. The full prompt plus the
reserve must fit the context or a \code{relm_error_context_overflow} is raised
before generation. No earlier text is silently removed.

Keep the model file unchanged and available. File checks and full replay
cost time on every call. Save only the returned history with \code{\link[base:readRDS]{saveRDS()}}.
Reopening checks the model, native build, system, context and requested
threads (zero denotes the default). Runtime thread caps can still apply.
History is editable plain data. It contains no handle or native cache.
Keep the draft to retry after an error, interruption or incomplete reply.
}
\examples{
\dontrun{
m <- llm("qwen2.5-0.5b-instruct-q8_0.gguf", backend = "cpu")
instruction <- "Answer in one sentence."
a <- llm_chat(m, "Name a fruit.", instruction)
if (a$finish_reason == "stop") {
  b <- llm_chat(m, "What colour can it be?", instruction, a$history)
  print(b$text)
}
close(m)
}
}
\seealso{
\code{\link[=llm_generate]{llm_generate()}} for independent prompts.
}
