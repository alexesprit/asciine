---
name: tooling-retrospective
description: Retrospectively analyze a completed development task to identify concrete gaps in tooling, diagnostics, skills, documentation, and development workflows. Use only when explicitly requested by the user.
---

# Tooling Retrospective

## Purpose

Identify evidence-based opportunities to improve the project's development infrastructure based on actual experience from a completed task.

The goal is not to maximize the number of tools or automate everything. The goal is to reduce unnecessary work, improve diagnostic capabilities, increase verification confidence, and make future development more effective.

## Scope

Analyze the work performed during the current task, including:

- Investigation and implementation attempts.
- Commands, scripts, and tools used.
- Failed approaches and workarounds.
- Debugging and verification activities.
- Information that was difficult to discover.
- Temporary instrumentation or diagnostic artifacts.
- Repeated operations and unnecessary iterations.

Do not perform a general repository audit unless explicitly requested.

## Analysis

Examine the following categories where relevant.

### Tooling

- Missing or insufficient development tools.
- Repeated manual operations.
- Temporary scripts that could have reusable value.
- Existing tools that required awkward workarounds.
- Excessive setup or execution overhead.

### Diagnostics and verification

- Internal state that was difficult or impossible to inspect.
- Failures that were difficult to reproduce or isolate.
- Results that could not be independently verified.
- Diagnostic information that required temporary code changes.
- Existing tests or verification tools that provided insufficient evidence.

### Skills and documentation

- Procedures that had to be rediscovered or invented.
- Project conventions that were unclear or difficult to locate.
- Knowledge that could benefit future agents.
- Existing skills or documentation that were incomplete, misleading, or difficult to use.

### Workflow

- Unnecessary iterations or duplicated work.
- Expensive feedback loops.
- Manual coordination between tools or development stages.
- Operations that could become simpler through improvements to existing workflows.

## Evidence requirements

Every finding must be grounded in an actual experience from the completed task.

For each finding:

1. Describe the concrete problem encountered.
2. Identify the affected operation and relevant evidence.
3. Explain how the problem was handled during the task.
4. Describe its actual impact on effort, iteration speed, or verification confidence.
5. Identify the likely root cause.
6. Propose the smallest practical improvement, if one is apparent.
7. Assess whether the problem is task-specific or likely to recur.

Distinguish observed facts from estimates and predictions.

Before recommending a new tool, check whether an existing tool already addresses the need or could be extended.

Distinguish between:

- A genuinely missing capability.
- A limitation of an existing capability.
- Poor discoverability of an existing capability.
- Insufficient documentation or knowledge.
- Incorrect use of an existing capability.
- A reasonable one-off operation that does not justify automation.

Do not treat every temporary script or manual operation as a tooling deficiency.

## Prioritization

Classify findings by their primary impact:

- **High:** Prevented reliable verification, blocked progress, or created a substantial correctness risk.
- **Medium:** Caused meaningful additional work, repeated iterations, or diagnostic difficulty.
- **Low:** Minor inconvenience or an optional ergonomic improvement.

Consider expected recurrence and maintenance cost separately from impact.

A one-time correctness or verification problem may justify an improvement even without repeated occurrences.

Prefer small extensions to existing capabilities over introducing new tools, frameworks, or abstractions.

## Output

Start with a concise assessment of whether the existing development infrastructure was sufficient for the completed task.

Present findings in descending order of impact using the following structure:

### [Finding title]

- **Category:**
- **Impact:** High / Medium / Low
- **Observed problem:**
- **Evidence:**
- **Workaround:**
- **Actual cost or consequence:**
- **Likely root cause:**
- **Proposed improvement:**
- **Expected recurrence:**
- **Recommendation:** Address now / Collect more evidence / Defer

Conclude with a short list of the improvements worth considering and explain why.

If no meaningful gaps were encountered, report:

"No meaningful tooling or workflow gaps identified during this task."

Do not manufacture findings to populate the report.

If the available task history is incomplete, explicitly state the limitation and restrict conclusions to the available evidence.

## Constraints

This is a read-only retrospective.

Do not:

- Implement proposed improvements.
- Modify source code, tools, skills, or documentation.
- Expand the original task scope.
- Create backlog items without explicit approval.
- Recommend speculative infrastructure without demonstrated need.
- Confuse unfamiliarity with existing tools with missing functionality.

The user decides which improvements, if any, should be implemented.
