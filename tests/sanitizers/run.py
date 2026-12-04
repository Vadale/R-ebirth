#!/usr/bin/env python3
"""Download-free Linux native sanitizer acceptance. Python standard library only."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import sys
from urllib.parse import quote

TOOLCHAIN = "nightly-2025-02-01"
TARGET = "x86_64-unknown-linux-gnu"
CLANG_VERSION = "19.1.1"
NATIVE_FLAGS = ["-fsanitize=address,undefined", "-fno-sanitize-recover=all",
                "-fno-omit-frame-pointer", "-O1", "-g"]
RUST_FLAGS = ["-Zsanitizer=address", "-Zexternal-clangrt", "-Cforce-frame-pointers=yes",
              "-Cdebuginfo=2", "-Clinker=clang++-19",
              "-Clink-arg=-fsanitize=address,undefined", "-Clink-arg=-lstdc++"]
# rustc passes -nodefaultlibs: clang++ alone does not link the C++ ABI required
# by the sanitizer runtime's dynamic-type checks. Keep that linkage explicit.
# All selected functions are unconditional; model cases use the committed fixture.
# No model-gated/vision test is selected. Source guards below fail on skip/return
# additions; libtest JSON must independently report exactly one executed success.
LEGACY_CASES = {
    "synthetic_intervene": ["engine_interventions_match_numpy_oracle_and_are_reversible"],
    "synthetic_trace": ["engine_activations_match_numpy_oracle_within_tolerance"],
    "synthetic_spill": ["over_budget_spills_and_the_file_equals_the_in_memory_capture",
                        "an_existing_spill_file_is_rejected_without_truncation_or_cleanup",
                        "spill_creation_rejects_symlinks_and_preserves_their_targets"],
    "synthetic_generate": ["greedy_generation_matches_numpy_golden",
                           "sampling_is_deterministic_under_a_fixed_seed"],
    "synthetic_embed": ["engine_embeddings_match_numpy_oracle_within_tolerance"],
    "async_synthetic": ["async_synthetic_owned_handoff_preserves_golden_and_sampling"],
    "rebirth_llm": [
        "async_job::tests::async_cancel_busy_and_shutdown_return_ownership",
        "async_job::tests::async_worker_panic_and_error_release_the_domain",
        "async_job::tests::async_synthetic_failure_returns_original_context_and_shared_parent",
        "async_job::tests::async_cancel_real_prefill_sample_and_prompt_boundaries_recover",
        "async_job::tests::stream_full_queue_cancel_discard_and_drain_wake_producer",
        "async_job::tests::stream_shutdown_and_failures_after_backpressure_release_ownership",
    ],
}
LIVE_CASES = {
    "rebirth_llm": [
        "async_job::tests::live_state_order_and_correlated_acknowledgement",
        "async_job::tests::live_state_cancel_and_discard_wake_without_current_token",
        "async_job::tests::live_publication_signal_is_not_a_wait_wakeup",
        "async_job::tests::live_async_synthetic_memory_and_spill_preserve_token_order",
        "live_capture::tests::same_context_toggle_and_worker_move_preserve_generation",
        "live_capture::tests::observer_failure_detaches_capture",
        "live_capture::tests::capture_filters_and_context_full_boundary",
        "live_capture::tests::source_rows_and_logits_match_independent_prefix_goldens",
        "live_capture::tests::allocation_formula_covers_tiny_and_wide_capture_capacities",
        "live_spill::tests::live_spill_completed_fragments_and_delivery_ownership",
        "live_spill::tests::live_spill_writer_failure_and_cancel_remove_unpublished_files",
        "live_spill::tests::live_spill_padding_boundary_preserves_per_file_and_call_bounds",
        "live_spill::tests::live_spill_shorter_label_body_fits_reserved_workspace",
        "live_spill::tests::live_spill_long_label_uses_one_row_above_internal_target",
        "live_spill::tests::live_spill_full_queue_cancel_wakes_producer",
    ],
}
STEERING_CASES = {
    "rebirth_llm": [
        "async_job::tests::f6b_history_preserving_updates_match_independent_goldens",
        "async_job::tests::f6b_partial_identical_and_terminal_replies_preserve_revision",
        "async_job::tests::f6b_invalid_reply_after_update_restores_original_adapter",
        "async_job::tests::f6b_cancel_and_close_after_update_restore_original_adapter",
        "async_job::tests::f6b_setter_reset_and_panic_failures_have_explicit_ownership",
        "async_job::tests::f6b_zero_initial_coefficient_is_probed_before_activation",
        "async_job::tests::f6b_original_direction_mismatch_fails_before_publication",
        "live_steering::tests::f6b_rebuild_preserves_original_order_and_f64_products",
        "live_steering::tests::f6b_rebuild_rejects_scalar_product_and_sum_overflow",
        "live_state::tests::f6b_shape_preflight_matches_owned_request_and_full_memory_ledger",
    ],
}
CASES = {binary: names + LIVE_CASES.get(binary, []) + STEERING_CASES.get(binary, [])
         for binary, names in LEGACY_CASES.items()}
SCOPED_SELECTIONS = ("live-only", "steering-only")
UNIT_TEST_SOURCES = {
    "async_job": "src/async_job.rs",
    "live_capture": "src/live_capture.rs",
    "live_spill": "src/live_spill.rs",
    "live_steering": "src/live_steering.rs",
    "live_state": "src/live_state.rs",
}
INCLUDED_TEST_SOURCES = {name: "src/live_steering_tests.rs"
                         for name in STEERING_CASES["rebirth_llm"]
                         if name.startswith("async_job::tests::")}
WORK_MARKERS = {
    "synthetic_intervene": "intervene engine-vs-oracle max",
    "synthetic_trace": "engine-vs-oracle activations max",
    "synthetic_embed": "engine-vs-oracle embeddings max",
}
# This existing test prints to stdout. Let libtest encode its captured output in
# the named success event; arbitrary non-JSON stdout must still fail closed.
CAPTURED_WORK_MARKERS = {
    "live_capture::tests::source_rows_and_logits_match_independent_prefix_goldens":
        "F6_GOLDEN activation_values=3840 ",
    "async_job::tests::f6b_history_preserving_updates_match_independent_goldens":
        "F6B_GOLDEN compared_values=3360 ",
}
FINDING = re.compile(r"ERROR: (?:AddressSanitizer|LeakSanitizer)|"
                     r"SUMMARY: (?:AddressSanitizer|UndefinedBehaviorSanitizer)|runtime error:")


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def selected_cases(selection="full"):
    selections = {"full": CASES, "live-only": LIVE_CASES, "steering-only": STEERING_CASES}
    require(selection in selections, f"unknown sanitizer selection: {selection}")
    cases = selections[selection]
    return {binary: list(names) for binary, names in cases.items()}


def test_source(binary, name):
    require(binary in CASES and name in CASES[binary], f"unselected test source: {binary}::{name}")
    # These functions are included inside async_job::tests, so their Rust test
    # namespace differs from the file that contains the actual guarded body.
    if binary == "rebirth_llm" and name in INCLUDED_TEST_SOURCES:
        return INCLUDED_TEST_SOURCES[name]
    if binary == "rebirth_llm":
        parts = name.split("::")
        require(len(parts) == 3 and parts[1] == "tests" and parts[0] in UNIT_TEST_SOURCES,
                f"unknown unit test module: {name}")
        return UNIT_TEST_SOURCES[parts[0]]
    return f"tests/{binary}.rs"


def build_command(cases):
    command = ["cargo", "test", "--locked", "-p", "rebirth-llm", "--target", TARGET,
               "-Zbuild-std", "--no-run", "--lib", "--message-format=json", "-vv"]
    for name in cases:
        if name != "rebirth_llm":
            command += ["--test", name]
    return command


def library_build_command():
    # Unit-test-only cargo test emits a libtest executable, not the production
    # rlib required by the compiled Rust archive audit. Reuse the same target,
    # flags and native objects; do not build or execute unrelated test targets.
    return ["cargo", "build", "--locked", "-p", "rebirth-llm", "--target", TARGET,
            "-Zbuild-std", "--lib", "--message-format=json", "-vv"]


def test_command(binary, name):
    return [binary, "--exact", name, "--test-threads=1", "--format=json", "-Zunstable-options",
            "--show-output" if name in CAPTURED_WORK_MARKERS else "--nocapture"]


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def test_log_label(name):
    # Rust module separators are valid test IDs but upload-artifact rejects ':'
    # in filenames. Percent encoding preserves distinct IDs without changing
    # the exact libtest filter or the identity recorded in the receipt.
    return "test-" + quote(name, safe="")


def check_fault(status, output, marker):
    require(status == 1, f"fault probe did not terminate with the expected sanitizer exit 1: {status}")
    require(marker in output, "fault probe failed without its sanitizer diagnostic")


def check_runtime_symbols(output):
    for symbol in ("__asan_init", "__ubsan_handle_add_overflow_abort"):
        require(re.search(r"\b[TtWw] " + symbol + r"$", output, re.M),
                f"binary lacks a defined runtime symbol: {symbol}")


def check_test_events(output, name):
    events = [json.loads(line) for line in output.splitlines() if line.strip()]
    require(all(isinstance(item, dict) for item in events), "libtest event must be a JSON object")
    require([(item.get("type"), item.get("event")) for item in events] ==
            [("suite", "started"), ("test", "started"), ("test", "ok"), ("suite", "ok")],
            "expected exactly ordered libtest suite/test success events")
    tests = [(item.get("name"), item.get("event")) for item in events
             if item.get("type") == "test"]
    require(tests == [(name, "started"), (name, "ok")],
            f"missing, skipped, failed, duplicate or wrong executed test: {name}: {tests}")
    suites = [item for item in events if item.get("type") == "suite"]
    require(len(suites) == 2 and suites[0].get("event") == "started"
            and suites[0].get("test_count") == 1 and suites[1].get("event") == "ok"
            and suites[1].get("passed") == 1 and suites[1].get("failed") == 0
            and suites[1].get("ignored") == 0, f"not exactly one passing test: {name}")
    if name in CAPTURED_WORK_MARKERS:
        successes = [item for item in events if item.get("type") == "test"
                     and item.get("name") == name and item.get("event") == "ok"]
        captured = successes[0].get("stdout")
        require(isinstance(captured, str) and CAPTURED_WORK_MARKERS[name] in captured,
                f"missing captured forward-pass marker: {name}")


def check_unconditional_source(source, name):
    # The selected tests use rustfmt's same-indent closing brace. Stop there,
    # before following helpers: their returns must not contaminate this guard.
    # This is conservative source-format checking, not a Rust parser/control-flow proof.
    short = name.split("::")[-1]
    matches = list(re.finditer(r"(?m)^(?P<indent>[ \t]*)#\[test\][ \t]*\n"
                              r"(?P=indent)fn " + re.escape(short) + r"\(\)[ \t]*\{", source))
    require(len(matches) == 1, f"missing unconditional #[test] function: {name}")
    return check_function_body(source, matches[0], name)


def check_function_body(source, match, name):
    tail = source[match.end():]
    first_line = tail.split("\n", 1)[0]
    if first_line.strip():
        require("\n" not in tail and first_line.rstrip().endswith("}"),
                f"selected test requires a separate closing-brace line: {name}")
        body = first_line.rstrip()[:-1]
    else:
        close = re.search(r"(?m)^" + re.escape(match["indent"]) + r"\}[ \t]*$", tail)
        require(close is not None, f"missing selected test closing brace: {name}")
        body = tail[:close.start()]
    body = re.sub(r"//[^\n]*", "", body)
    require(not re.search(r"\breturn\b|#\[ignore|\b(?:option_env!|env::var)|\b(?:SKIP|skip!)", body),
            f"selected test contains a possible early-return/model skip: {name}")
    return body


def cargo_build_events(output):
    """Separate Cargo JSON from the build-script lines emitted by -vv.

    Keep those lines in the raw receipt. They are never compiler-artifact events,
    even when the build script prints JSON-looking text after its Cargo prefix.
    """
    events, finished = [], []
    for line in output.splitlines():
        if not line.strip():
            continue
        if re.match(r"^\[[A-Za-z0-9_-]+ [0-9][^\]]*\] ", line):
            continue
        event = json.loads(line)  # malformed/unrecognized output still fails
        require(isinstance(event, dict), "Cargo event must be a JSON object")
        events.append(event)
        if event.get("reason") == "build-finished":
            finished.append(event.get("success"))
    require(finished == [True], "missing, failed or duplicate Cargo build-finished event")
    return events


def build_artifacts(output, cases=None):
    cases = CASES if cases is None else cases
    artifacts = {}
    for event in cargo_build_events(output):
        if event.get("reason") == "compiler-artifact" and event.get("executable"):
            name = event["target"]["name"]
            if name in CASES and event["profile"]["test"]:
                require(name in cases, f"unselected test binary was built: {name}")
                require(name not in artifacts, f"duplicate artifact {name}")
                artifacts[name] = Path(event["executable"])
    require(set(artifacts) == set(cases), "missing selected test binary")
    return artifacts


def library_artifact(output):
    matches = [event for event in cargo_build_events(output)
               if event.get("reason") == "compiler-artifact"
               and event.get("target", {}).get("name") == "rebirth_llm"]
    require(len(matches) == 1, "missing or duplicate production library artifact")
    event = matches[0]
    require(event.get("profile", {}).get("test") is False
            and event.get("executable") is None
            and event["target"].get("kind") == ["lib"],
            "expected a production library, not a libtest executable")
    archives = [Path(name) for name in event.get("filenames", []) if name.endswith(".rlib")]
    require(len(archives) == 1 and archives[0].name.startswith("librebirth_llm"),
            "missing or ambiguous production rlib filename")
    return archives[0]


def rust_archive_artifacts(outputs):
    # Cargo may compile a dependency differently for libtest and the production
    # library. Bind the audit to every declared artifact in those actual builds,
    # rather than assuming one filename glob across the shared target directory.
    required = ("rebirth_llm", "std")
    archives = {crate: {} for crate in required}
    for stage, output in outputs.items():
        seen = set()
        for event in cargo_build_events(output):
            crate = event.get("target", {}).get("name")
            if event.get("reason") != "compiler-artifact" or crate not in archives:
                continue
            if event.get("profile", {}).get("test") is True:
                continue
            require(crate not in seen, f"duplicate {crate} library artifact in {stage}")
            seen.add(crate)
            require(event.get("profile", {}).get("test") is False
                    and event.get("executable") is None
                    and event["target"].get("kind") == (["rlib"] if crate == "std" else ["lib"]),
                    f"invalid production library artifact for {crate} in {stage}")
            paths = [Path(name) for name in event.get("filenames", []) if name.endswith(".rlib")]
            require(len(paths) == 1 and paths[0].is_absolute()
                    and re.fullmatch(r"lib" + crate + r"(?:-[0-9a-f]+)?\.rlib", paths[0].name),
                    f"missing or ambiguous declared Rust archive for {crate} in {stage}")
            archives[crate].setdefault(paths[0], []).append(stage)
    require(all(archives.values()), "missing required declared Rust archive")
    return archives


# Production C translation units used by the spill writer. The test decoder
# shares the bridge build but cannot supply evidence for any of these sources.
SPILL_SOURCES = ("encode.c", "arena.c", "core.c", "flatcc_runtime.c", "upstream/nanoarrow_ipc.c")


def spill_bridge_archive(output, target):
    links = [event for event in cargo_build_events(output)
             if event.get("reason") == "build-script-executed"
             and "static:+whole-archive,-bundle=relm-grammar" in event.get("linked_libs", [])]
    require(len(links) == 1, "expected one Cargo build script linking relm-grammar")
    directory = Path(links[0]["out_dir"]) / "relm-native"
    require(directory.is_relative_to(target)
            and f"native={directory}" in links[0]["linked_paths"],
            "missing target-local native bridge link path")
    archive = directory / "librelm-grammar.a"
    require(archive.is_file(), f"missing linked native bridge: {archive}")
    return archive


def audit_spill_writer(ipc, records, archive, ar):
    # llvm-ar p returns binary bytes. Compare the actual archive members with
    # the objects whose compile flags and undefined symbols were inspected.
    members = subprocess.check_output([ar, "t", archive], text=True).splitlines()
    result = {}
    for source in SPILL_SOURCES:
        matches = [r for r in records if Path(r["source"]) == ipc / source]
        require(len(matches) == 1, f"missing or duplicate spill writer compilation: {source}")
        record = matches[0]
        require(record["asan_access"] and record["ubsan"],
                f"spill writer lacks ASan/UBSan instrumentation: {source}")
        member = Path(record["object"]).name
        require(members.count(member) == 1, f"missing or ambiguous spill writer member: {member}")
        data = subprocess.check_output([ar, "p", archive, member])
        require(hashlib.sha256(data).hexdigest() == record["sha256"],
                f"linked spill writer differs from audited object: {source}")
        result[source] = {"member": member, "sha256": record["sha256"]}
    return result


class Run:
    def __init__(self, root, evidence, target, selection="full"):
        self.root, self.evidence, self.target = root, evidence, target
        self.selection, self.cases = selection, selected_cases(selection)
        self.workspace = root / "rebirth/src/rust"
        self.env = dict(os.environ)
        for key in list(self.env):
            if (key in ("RUSTFLAGS", "CARGO_ENCODED_RUSTFLAGS", "RUSTC_WRAPPER",
                        "RUSTC_WORKSPACE_WRAPPER", "CFLAGS", "CXXFLAGS", "LDFLAGS",
                        "LD_PRELOAD", "ASAN_OPTIONS", "UBSAN_OPTIONS", "LSAN_OPTIONS")
                    or key.startswith("CARGO_TARGET_") or "COMPILER_LAUNCHER" in key):
                self.env.pop(key)
        self.env.update({
            "RUSTUP_TOOLCHAIN": TOOLCHAIN, "CC": "clang-19", "CXX": "clang++-19",
            "CARGO_TARGET_DIR": str(target), "CARGO_INCREMENTAL": "0", "CARGO_BUILD_JOBS": "2",
            "CARGO_TARGET_X86_64_UNKNOWN_LINUX_GNU_RUSTFLAGS": " ".join(RUST_FLAGS),
            "RELM_NATIVE_SANITIZERS": "address,undefined", "SOURCE_DATE_EPOCH": "1700000000",
            "CCACHE_DISABLE": "1", "SCCACHE_DISABLE": "1", "RUST_TEST_THREADS": "1",
            "ASAN_OPTIONS": "detect_leaks=1:halt_on_error=1:abort_on_error=0:detect_stack_use_after_return=1",
            "UBSAN_OPTIONS": "halt_on_error=1:print_stacktrace=1",
            "ASAN_SYMBOLIZER_PATH": "/usr/bin/llvm-symbolizer-19",
        })
        self.commands = evidence / "commands.jsonl"

    def command(self, argv, label, timeout=120, check=True, cwd=None):
        argv = [str(arg) for arg in argv]
        with self.commands.open("a") as stream:
            stream.write(json.dumps({"command": argv, "cwd": str(cwd or self.workspace),
                                     "timeout_seconds": timeout, "label": label}) + "\n")
        if not label.startswith("object-"):
            print(f"Running {label}", flush=True)
        out_path, err_path = self.evidence / f"{label}.out", self.evidence / f"{label}.err"
        # Stream into files so a timeout/cancellation retains the original output.
        # GNU timeout kills descendants too; no orphaned engine build remains.
        with out_path.open("w") as out, err_path.open("w") as err:
            result = subprocess.run(["timeout", "--signal=TERM", "--kill-after=15", str(timeout), *argv],
                                    cwd=cwd or self.workspace, env=self.env, stdout=out, stderr=err)
        output, errors = out_path.read_text(errors="replace"), err_path.read_text(errors="replace")
        with self.commands.open("a") as stream:
            stream.write(json.dumps({"label": label, "status": result.returncode}) + "\n")
        if check:
            require(result.returncode == 0,
                    f"{label} exited {result.returncode}; see retained {out_path.name}/{err_path.name}")
        return result.returncode, output, errors

    def preflight(self):
        require(sys.platform == "linux" and os.uname().machine == "x86_64", "Linux x86_64 required")
        require(not self.target.exists(), "sanitizer target must be a new, empty path")
        self.target.mkdir(parents=True)
        _, rust, _ = self.command(["rustc", "-vV"], "rust-version")
        require("LLVM version: 19." in rust, "pinned Rust no longer uses LLVM 19")
        for compiler in ("clang-19", "clang++-19"):
            _, version, _ = self.command([compiler, "--version"], compiler + "-version")
            require(f"clang version {CLANG_VERSION}" in version, "unexpected Clang version")
        self.command(["cargo", "--version"], "cargo-version")
        self.command(["cmake", "--version"], "cmake-version")
        self.command(["uname", "-a"], "platform")
        self.command(["dpkg-query", "-W", "clang-19", "llvm-19", "libclang-rt-19-dev"], "packages")
        _, head, _ = self.command(["git", "rev-parse", "HEAD"], "source-head", cwd=self.root)
        _, files, _ = self.command(["git", "ls-files", "-z"], "source-files", cwd=self.root)
        source = {name: digest(self.root / name) for name in files.split("\0")
                  if name and (self.root / name).is_file()}
        manifest = {"source_commit": head.strip(), "tracked_file_sha256": source,
                    "selection": self.selection, "selected_tests": self.cases,
                    "flags": {key: self.env[key] for key in ("CARGO_TARGET_DIR", "CARGO_INCREMENTAL",
                        "CARGO_BUILD_JOBS", "CARGO_TARGET_X86_64_UNKNOWN_LINUX_GNU_RUSTFLAGS",
                        "RELM_NATIVE_SANITIZERS", "ASAN_OPTIONS", "UBSAN_OPTIONS", "CCACHE_DISABLE",
                        "SCCACHE_DISABLE", "CC", "CXX", "SOURCE_DATE_EPOCH", "RUSTUP_TOOLCHAIN")},
                    "ci": {key: os.environ.get(key) for key in ("GITHUB_SHA", "GITHUB_RUN_ID",
                            "GITHUB_RUN_ATTEMPT", "GITHUB_JOB", "RUNNER_NAME")}}
        (self.evidence / "provenance.json").write_text(json.dumps(manifest, indent=2) + "\n")
        _, resource, _ = self.command(["clang-19", "--print-resource-dir"], "clang-resource-dir")
        runtimes = sorted((Path(resource.strip()) / "lib/linux").glob("*san*x86_64*"))
        require(any("asan" in path.name for path in runtimes), "missing Clang ASan runtime")
        (self.evidence / "runtime-digests.json").write_text(json.dumps(
            {str(path): digest(path) for path in runtimes if path.is_file()}, indent=2) + "\n")
        for binary, names in self.cases.items():
            for name in names:
                source = (self.workspace / "rebirth-llm" / test_source(binary, name)).read_text()
                check_unconditional_source(source, name)
        self.probes()

    def probes(self):
        controls = self.evidence / "controls"
        controls.mkdir()
        source = self.root / "tests/sanitizers"
        for instrumented in (True, False):
            suffix = "instrumented" if instrumented else "plain"
            objects = []
            for compiler, language, name in (("clang-19", "c", "c_probe"),
                                              ("clang++-19", "c++", "cpp_probe")):
                obj = controls / f"{name}-{suffix}.o"
                # ASan-only access probes must reach ASan rather than UBSan's
                # array-index check; a pointer dereference is used by the probe.
                flags = NATIVE_FLAGS if instrumented else ["-O1", "-g"]
                self.command([compiler, "-x", language, *flags, f"-DPROBE_NAME={name}",
                              "-c", source / "probe.c", "-o", obj], f"compile-{name}-{suffix}")
                objects.append(obj)
            binary = controls / f"probe-{suffix}"
            flags = RUST_FLAGS if instrumented else ["-Clinker=clang++-19"]
            self.command(["rustc", "--edition=2021", "--target", TARGET, *flags,
                          *[f"-Clink-arg={obj}" for obj in objects], source / "probe.rs",
                          "-o", binary], f"link-probe-{suffix}")
            _, out, err = self.command([binary, "safe"], f"safe-{suffix}")
            require("mixed-language safe control executed" in out and not FINDING.search(err),
                    "mixed-language safe control did not execute cleanly")
            _, symbols, _ = self.command(["llvm-nm-19", "--defined-only", binary], f"symbols-{suffix}")
            if instrumented:
                check_runtime_symbols(symbols)
                self.command(["ldd", binary], "runtime-linkage-probe")
                for mode in ("rust-asan", "c-asan", "cpp-asan", "cpp-ubsan"):
                    status, out, err = self.command([binary, mode], mode, check=False)
                    marker = "runtime error: signed integer overflow" if mode == "cpp-ubsan" else "ERROR: AddressSanitizer: stack-buffer-overflow"
                    check_fault(status, out + err, marker)
            else:
                try:
                    check_runtime_symbols(symbols)
                except RuntimeError:
                    (self.evidence / "uninstrumented-control.txt").write_text(
                        "PASS: the identical safe probe without instrumentation was rejected.\n")
                else:
                    raise RuntimeError("uninstrumented control was incorrectly accepted")
        print("Sanitizer runtime, fault and uninstrumented controls passed", flush=True)

    def build(self):
        _, output, _ = self.command(build_command(self.cases), "build", timeout=4200)
        artifacts = build_artifacts(output, self.cases)
        build_outputs = {"build": output}
        library = None
        if self.selection in SCOPED_SELECTIONS:
            _, output, _ = self.command(library_build_command(), "build-library", timeout=1200)
            build_outputs["build-library"] = output
            library = library_artifact(output)
            require(library.is_file(), "reported production library is absent")
            (self.evidence / "library-artifact.json").write_text(json.dumps(
                {"archive": str(library), "sha256": digest(library)}, indent=2) + "\n")
        self.audit_objects(build_outputs)
        # Bind the engine wrapper and rebuilt Rust std to their ASan compile commands.
        build_log = (self.evidence / "build.err").read_text()
        if library is not None:
            build_log += "\n" + (self.evidence / "build-library.err").read_text()
        rust_objects = []
        declared = rust_archive_artifacts(build_outputs)
        for crate, archives in declared.items():
            lines = [line for line in build_log.splitlines()
                     if re.search(r"--crate-name " + crate + r"\s", line)
                     and "--target x86_64-unknown-linux-gnu" in line]
            require(lines and all("-Zsanitizer=address" in line and "-Zexternal-clangrt" in line
                                  for line in lines), f"missing ASan rustc command for {crate}")
            for index, (archive, stages) in enumerate(archives.items()):
                debug = self.target / TARGET / "debug"
                require(archive.parent in (debug, debug / "deps") and archive.is_file(),
                        f"declared Rust archive is missing or outside target: {archive}")
                if crate == "rebirth_llm" and library is not None:
                    require(digest(archive) == digest(library),
                            "production library differs from the audited Rust archive")
                label = f"rust-object-{crate}" + (f"-{index}" if len(archives) > 1 else "")
                _, symbols, _ = self.command(["llvm-nm-19", "--undefined-only", archive], label)
                require("__asan_" in symbols,
                        f"compiled Rust archive lacks ASan references: {archive}")
                rust_objects.append({"crate": crate, "archive": str(archive),
                                     "sha256": digest(archive), "asan": True,
                                     "cargo_stages": stages, "symbols_file": label + ".out"})
        (self.evidence / "rust-objects.json").write_text(json.dumps(rust_objects, indent=2) + "\n")
        return artifacts

    def audit_objects(self, build_outputs):
        databases = sorted(self.target.rglob("compile_commands.json"))
        require(len(databases) == 2, "expected exactly engine and native-bridge compile databases")
        records, graph_object = [], None
        for index, database in enumerate(databases):
            shutil.copyfile(database, self.evidence / f"compile_commands-{index}.json")
            commands = json.loads(database.read_text())
            require(commands, "empty native compilation database")
            for entry in commands:
                args = entry.get("arguments") or shlex.split(entry["command"])
                require(Path(args[0]).name in ("clang-19", "clang++-19"), "compiler cache/wrong compiler")
                for flag in NATIVE_FLAGS:
                    require(flag in args, f"native compile lacks {flag}: {entry['file']}")
                require(not any(arg.startswith("-fno-sanitize=") for arg in args),
                        "native object disables a sanitizer")
                obj = Path(entry["directory"]) / args[args.index("-o") + 1]
                require(obj.is_file(), f"compiled native object missing: {obj}")
                label = f"object-{len(records):04d}"
                _, symbols, _ = self.command(["llvm-nm-19", "--undefined-only", obj], label)
                require("__asan_" in symbols, f"native object has no ASan references: {obj}")
                records.append({"source": entry["file"], "object": str(obj), "sha256": digest(obj),
                                "asan": True, "asan_access": bool(re.search(r"__asan_(?:report_|load|store|mem)", symbols)),
                                "ubsan": "__ubsan_" in symbols})
                if Path(entry["file"]).name == "llama-graph.cpp":
                    require("__ubsan_" in symbols, "patched graph lacks UBSan references")
                    graph_object = obj
        for name in ("grammar.cpp", "abi.cpp", "spill_lease.cpp"):
            require(any(Path(record["source"]).name == name for record in records),
                    f"native bridge source not instrumented: {name}")
        require(any(record["ubsan"] and Path(record["source"]).name in
                    ("grammar.cpp", "abi.cpp", "spill_lease.cpp") for record in records),
                "native bridge objects lack UBSan references")
        require(any(record["ubsan"] and record["source"].endswith(".c") for record in records),
                "C engine objects lack UBSan references")
        require(graph_object is not None, "patched graph object missing")
        _, disassembly, _ = self.command(["llvm-objdump-19", "-dr", "--demangle", graph_object],
                                         "patched-build-cvec-disassembly")
        functions = re.split(r"(?m)^[0-9a-f]+ <", disassembly)
        cvec = [part for part in functions if part.startswith("llm_graph_context::build_cvec(")]
        require(len(cvec) == 1 and "__asan_" in cvec[0] and "__ubsan_" in cvec[0],
                "build_cvec machine code lacks ASan/UBSan calls")
        (self.evidence / "native-objects.json").write_text(json.dumps(records, indent=2) + "\n")
        ipc = self.workspace / "rebirth-llm/native/ipc"
        bridges = {spill_bridge_archive(log, self.target) for log in build_outputs.values()}
        linked = [{"archive": str(archive), "sha256": digest(archive),
                   "sources": audit_spill_writer(ipc, records, archive, "llvm-ar-19")}
                  for archive in sorted(bridges)]
        (self.evidence / "spill-writer.json").write_text(json.dumps(linked, indent=2) + "\n")

    def execute(self, artifacts):
        require(set(artifacts) == set(self.cases), "unselected or missing execution binary")
        receipts = []
        for name, binary in artifacts.items():
            _, symbols, _ = self.command(["llvm-nm-19", "--defined-only", binary], f"binary-{name}-symbols")
            check_runtime_symbols(symbols)
            if name in ("synthetic_spill", "rebirth_llm"):
                for entry in ("relm_ipc_encode", "relm_ipc_scoped"):
                    require(re.search(r"^[0-9a-fA-F]+ [tT] " + entry + r"$", symbols, re.MULTILINE),
                            f"spill entry {entry} missing from {name}")
            self.command(["ldd", binary], f"binary-{name}-linkage")
            for test in self.cases[name]:
                label = test_log_label(test)
                _, output, errors = self.command(test_command(binary, test), label, timeout=180)
                check_test_events(output, test)
                require(not FINDING.search(output + errors), f"sanitizer finding in {test}")
                if name in WORK_MARKERS:
                    require(WORK_MARKERS[name] in errors, f"missing forward-pass marker: {name}")
                receipts.append({"selection": self.selection, "binary": name,
                                 "binary_sha256": digest(binary), "test": test,
                                 "source_file": test_source(name, test),
                                 "source_sha256": digest(self.workspace / "rebirth-llm" / test_source(name, test)),
                                 "stdout_file": f"{label}.out", "stderr_file": f"{label}.err",
                                 "status": "executed_ok", "stdout_sha256": digest(self.evidence / f"{label}.out"),
                                 "stderr_sha256": digest(self.evidence / f"{label}.err")})
                (self.evidence / "executed-tests.json").write_text(json.dumps(receipts, indent=2) + "\n")
                print(f"SANITIZER_EXECUTED {name}::{test}", flush=True)
        require(len(receipts) == sum(map(len, self.cases.values())), "incomplete sanitizer coverage")
        (self.evidence / "SUCCESS.txt").write_text(
            f"Selection: {self.selection}. {len(receipts)} required native CPU tests executed "
            "with ASan (Rust/C/C++) and UBSan (C/C++).\n"
            "No R/SEXP, vision, GPU, ThreadSanitizer or universal Rust UB claim.\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--evidence", type=Path, required=True)
    parser.add_argument("--target", type=Path, required=True)
    parser.add_argument("--selection", choices=("full", *SCOPED_SELECTIONS), default="full",
                        help="full suite (default), F6a live-state cases, or F6b steering cases")
    args = parser.parse_args()
    args.evidence.mkdir(parents=True, exist_ok=True)
    # A manual rerun into a retained evidence directory must never leave an old
    # success receipt visible when this invocation fails its isolation checks.
    (args.evidence / "SUCCESS.txt").unlink(missing_ok=True)
    runner = Run(Path(__file__).resolve().parents[2], args.evidence.resolve(), args.target.resolve(),
                 args.selection)
    try:
        runner.preflight()
        artifacts = runner.build()
        runner.execute(artifacts)
    except Exception as error:
        (runner.evidence / "FAILURE.txt").write_text(f"{type(error).__name__}: {error}\n")
        raise


if __name__ == "__main__":
    main()
