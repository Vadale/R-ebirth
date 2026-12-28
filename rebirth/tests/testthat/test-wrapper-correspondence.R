# Ordinary production and selftest R package CI; no model or inference.
test_that("native calls require registered symbol objects", {
  dll <- getLoadedDLLs()[["relm"]]
  expect_false(dll[["dynamicLookup"]])
  expect_true(dll[["forceSymbols"]])

  # The same registered generator must succeed by symbol in the test below.
  expect_error(.Call("wrap__make_relm_wrappers", TRUE, "relm", PACKAGE = "relm"))
})

test_that("installed wrappers match the loaded DLL metadata exactly", {
  symbol <- getDLLRegisteredRoutines("relm")$.Call[["wrap__make_relm_wrappers"]]
  expect_identical(symbol$numParameters, 2L)
  generated <- .Call(symbol, TRUE, "relm")
  expected <- new.env(parent = baseenv())
  eval(parse(text = generated), expected)
  ns <- asNamespace("relm")
  names <- ls(expected, all.names = TRUE)
  expect_true(length(names) >= 31L)
  for (name in names) {
    expect_true(exists(name, ns, inherits = FALSE), info = name)
    expect_identical(formals(ns[[name]]), formals(expected[[name]]), info = name)
    expect_identical(body(ns[[name]]), body(expected[[name]]), info = name)
  }
  actual <- grep("^rebirth_", ls(ns, all.names = TRUE), value = TRUE)
  # Internal native wrappers, including explicitly enabled fixtures, are the
  # entire rebirth_* namespace; public R functions use llm_* instead.
  expect_setequal(actual, names)
})
