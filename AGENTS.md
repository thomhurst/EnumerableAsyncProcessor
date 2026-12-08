# AGENTS.md

This file provides guidance to coding agents working in this repository.

## Repository Overview

EnumerableAsyncProcessor is a NuGet library for processing asynchronous tasks with controlled concurrency: one at a time, batched, rate limited, timed rate limited (e.g. requests-per-second), or fully parallel. The library multi-targets `net8.0`, `net9.0`, and `net10.0` and is strong-named (`Directory.Build.props` signs with `strongname.snk`; internals are visible to the test project).

## Commands

```powershell
# Build
dotnet build

# Run all tests (TUnit on Microsoft.Testing.Platform; global.json wires dotnet test to MTP)
dotnet test

# Run tests for a single target framework directly
dotnet run --project EnumerableAsyncProcessor.UnitTests -f net10.0

# Run a single test — TUnit uses --treenode-filter (/Assembly/Namespace/Class/Method), NOT --filter
dotnet run --project EnumerableAsyncProcessor.UnitTests -f net10.0 -- --treenode-filter "/*/*/*/TestMethodName"

# Run all tests in one class
dotnet run --project EnumerableAsyncProcessor.UnitTests -f net10.0 -- --treenode-filter "/*/*/ParallelAsyncProcessorTests/*"
```

TUnit test projects compile to executables; VSTest-style `dotnet test --filter` does not work. See the `tunit-testing` skill for full filter syntax.

CI (`.github/workflows/dotnet.yml`) runs the `EnumerableAsyncProcessor.Pipeline` project (a ModularPipelines app, `dotnet run -c Release` from that directory), which builds, tests, packs, and — on `main` — publishes to NuGet. Versioning comes from GitVersion (`GitVersion.yml` pins `next-version: 4.0.0`; keep that file present, its absence makes ModularPipelines generate a Mainline config that crashes on GitHub PR merge commits).

## Architecture

### Fluent API flow: extensions → builders → runnable processors

1. **Entry points** (`Extensions/EnumerableExtensions.cs`, `Extensions/AsyncEnumerableExtensions.cs`, `Builders/AsyncProcessorBuilder.cs`): `items.SelectAsync(...)` / `items.ForEachAsync(...)`, or `AsyncProcessorBuilder.WithItems(...)` / `.WithExecutionCount(n)` for source-less runs.
2. **Builders** (`Builders/`) capture the items, the delegate, and a `CancellationTokenSource` linked to the caller's token.
3. **Terminal methods** (`ProcessInParallel`, `ProcessInBatches`, `ProcessOneAtATime`) construct the matching processor from `RunnableProcessors/` and immediately call `StartProcessing()` — **processing begins at build time**, not on first await.

### Processor matrix

Processor classes vary along three axes, reflected in naming:

- **Input**: with items (`<TInput>`) vs. execution-count only (non-generic).
- **Output**: `Result*`-prefixed classes (in `RunnableProcessors/ResultProcessors/`) return values via `IAsyncProcessor<TOutput>` (`GetResultsAsync()`, `GetResultsAsyncEnumerable()`, `GetEnumerableTasks()`); unprefixed classes are fire-and-await (`WaitAsync()`).
- **Strategy**: `OneAtATime`, `Batch`, `Parallel`, `TimedRateLimitedParallel`.

`RunnableProcessors/AsyncEnumerable/` holds the `IAsyncEnumerable<T>`-source variants (Parallel, OneAtATime, Batch). File-name suffixes `_1`/`_2` distinguish generic arity (e.g. `BatchAsyncProcessor_1.cs` is `BatchAsyncProcessor<TInput>`).

### Core mechanics (read these before changing behavior)

- **`ProcessorLifecycle.cs`**: owns start/cancel/dispose shared by both base-class hierarchies. `AbstractAsyncProcessorBase` (void) and `ResultAbstractAsyncProcessorBase` (results) cannot share an ancestor because they fan out to differently typed `TaskCompletionSource` lists, so both delegate to this class. Cancellation is registered in `Start`, not the constructor, so a pre-cancelled token can never fire on a partially built instance. `DisposeAsync` waits up to 30 seconds for in-flight tasks; sync `Dispose` cancels without blocking.
- **TCS-per-item**: each item gets a `TaskCompletionSource`; `TaskWrapper.Process` never throws — it completes the item's TCS with the failure/cancellation instead, so one failed item cannot kill the run or leave awaiters hanging.
- **`WorkerPool.cs`**: rate-limited processors run a fixed pool of worker loops claiming items via `Interlocked.Increment` (P `Task.Run` tasks total, not N throttled tasks + semaphore). Timed rate limiting is a shared `TokenBucketRateLimiter` (`System.Threading.RateLimiting`): workers acquire a permit before starting each item, so `permitsPerWindow`/`window` bound the start rate independently of `maxConcurrency`.
- **Multi-targeting**: `EnumerableExtensions.ToIAsyncEnumerable` uses `Task.WhenEach` on `NET9_0_OR_GREATER` and a completion-order-bucket fallback otherwise. The test project targets `net8.0` specifically to exercise the fallback path — don't drop that TFM.

### Disposal contract

All processors implement `IDisposable`/`IAsyncDisposable`; the README documents the patterns users rely on (`await using`, safe double/early disposal). `IAsyncEnumerableProcessor` implementations are single-use and additionally dispose their internal linked `CancellationTokenSource` when `ExecuteAsync` completes; `IAsyncProcessor` objects returned from the builder pattern are the caller's responsibility. Preserve these semantics — there are dedicated regression tests (`DisposalRegressionTests`, `ExceptionFidelityTests`, `InputEnumerationRegressionTests`).

## Pull request reviews

- Bundle open issues that overlap or touch similar functionality into one PR instead of opening one PR per issue, as long as the diff stays coherent and reviewable. Before starting an issue, search for such companions. Deliver each bundled issue in full, with its own tests and its own `Closes #<N>` line. Keep unrelated work in separate PRs. Details: [Related issues](.agents/skills/issue-pr-loop/SKILL.md#related-issues).
- Changes that only edit documentation (including agent instructions and skills), code comments, or both can be pushed straight to `main` without a PR or review cycle, including when that bypasses the PR and status-check rules on `main`. Read the full diff first: every changed line must be documentation text or a comment. Comments that tools act on (such as `// @ts-ignore` or `// ReSharper disable`), docs-site code, configuration and dependencies, and workflow files are not included. Run the checks that cover the changed files first (for example the docs build, or a compile for XML doc comments), rebase on the latest `origin/main`, and never force-push. A change that also touches anything else goes through a PR.
- Every review cycle, check both review threads (`pulls/<N>/reviews`, `pulls/<N>/comments`, GraphQL `reviewThreads`) and PR conversation comments (`issues/<N>/comments`). Reviewers differ: Claude often posts its review as a conversation comment, while other agents use review threads. A finding on either surface needs a disposition before merge.
- Resolve each PR review thread, whether a human or a bot opened it, as soon as you have dispositioned it: the fix is pushed to the PR head and your reply names the commit, or your reply pushes back on the finding with evidence. Leave a thread open only while it has no disposition. If the reviewer replies after your disposition, unresolve the thread and handle the reply.

## Autonomous self-improvement

Treat every problem you notice as work to act on, whether you find it while testing, developing, reading code, reviewing, or doing anything else. Examples include bugs, flaky or failing tests, incorrect docs, misleading comments, broken tooling, and gaps in these instructions.

- If the fix is trivial and low-risk, fix it as part of the current work and mention it in the PR description.
- If the fix is out of scope for the current work, raise a GitHub issue at the point you discover it so it can be fixed later. Include what you saw, where you saw it (file and line, command, or CI run), how to reproduce it, and the expected behavior. Search existing issues first, and add to a matching issue instead of opening a duplicate. Write it as [Writing issues](#writing-issues) describes.
- Do not ignore a problem because it existed before your change or is unrelated to it.

### Writing issues

Every issue must be understood by a reader who has never seen EnumerableAsyncProcessor, from its title and first paragraph alone. This matters most in another project's repository: its maintainers do not know our code, terms or constraints, and an issue they cannot follow gets ignored or closed.

- **Title:** the observed problem or the requested capability in that project's own API terms, for example "`BasicPublishAsync` rejects `ReadOnlyMemory<byte>` header values". No EnumerableAsyncProcessor names or shorthand.
- **Summary first:** open with two or three plain sentences: what happens, what you expected, and why a user of that project would care. Details come after.
- **Their vocabulary, not ours:** do not use EnumerableAsyncProcessor's internal type, component or decision names, or our own targets and budgets; say what the code does instead. Use the project's issue template when it has one.
- **Short sections:** Summary, Reproduction, Expected and actual, Environment (exact versions); for a feature, Proposal instead of Expected and actual. The reproduction is minimal and self-contained, never needs EnumerableAsyncProcessor, and source links are pinned to the tag you checked.
- **One ask, stated once:** one problem per issue. End with a direct question or request, not a menu of options.
- **Cut what the maintainer does not need to act:** investigation narrative, hedging, our workarounds, local paths, worktree names, internal CI details. Mention EnumerableAsyncProcessor once, at the end, with a link to the tracking issue.
- **Check before filing:** search the project's open and closed issues, and its `main` branch and unreleased release notes, not only the version we use.
- **Reread as the maintainer:** could they tell within 30 seconds what is wrong and what you are asking? If a maintainer says an issue is unclear, rewrite the body in place, then reply with a short plain summary.

When a parked intermittent failure recurs, link the failing run on its issue and remove `on-hold` so the [issue/PR loop](.claude/skills/issue-pr-loop/SKILL.md) can pick it up again.
