---
name: reference-driven-rendering
description: Use only when the repository owner explicitly invokes $reference-driven-rendering to reproduce a supplied visual reference with the Asciine rendering engine. Never select this skill automatically for rendering or shader development, scene work, debugging, optimization, visual regression checks, or graphics discussions.
---

# Reference-driven rendering

Run this workflow only on the owner's explicit invocation. Treat AI-generated references as artistic targets whose details may be physically inconsistent or unsuitable for pixel-exact matching.

1. **Establish the baseline.** Agree on the target qualities and constraints from the request. Capture repeatable Asciine output at the intended presentation size and density. Match camera, framing, viewport, scale, seed, scene state or time, backend, and quality settings as applicable. Record the settings and any reference conditions you had to infer.
2. **Prioritize visible gaps.** Compare matched views and describe the most consequential differences in concrete terms. Trace each important gap to its likely owner in the production pipeline, from scene inputs through rendering and compositing to display.
3. **Assess and test capability.** Check which controls exist and whether the production path actually uses them. If a cause is uncertain or progress stalls, state a falsifiable hypothesis, predict what would disprove it, and vary one relevant factor against the baseline. Prefer that focused test to a broad parameter sweep. A failed calibration and a supported feature name are both insufficient evidence about production capability. Read [diagnostics](references/diagnostics.md) when choosing a fixture, inspecting intermediate outputs, or using an independent renderer to isolate the cause.
4. **Classify gaps and act on evidence.**
   - **Artistic or material calibration.** Tune existing controls within scope and check the result in context.
   - **Missing diagnostic controls.** Expose just enough state to test the competing explanations.
   - **Rendering or presentation defect.** Isolate where production behavior diverges from the expected result and use the repository's fix and verification procedures.
   - **Missing engine capability.** Demonstrate which required operation the existing path cannot express before proposing an addition.
   - **Performance or quality limitation.** Measure the tradeoff at the intended settings and report what the target budget permits.
   - **Reference quality that cannot be reproduced reliably under the constraints.** Document the constraint and the evidence, and show the closest repeatable result where possible.
   - **Unresolved cause.** Record the competing explanations and the next experiment that could distinguish them.
5. **Compare, repeat, and report.** Preserve matched baseline and candidate views. Judge the result at actual presentation density and size. For motion or changing environments, review animation and representative states. Use measurements to support visual assessment. Repeat where a meaningful gap has a testable next step. Present the comparisons, capture conditions, what improved, and the evidence behind each remaining difference for owner review. Identify unresolved causes and any owner decision needed.

Keep diagnostic experiments, technical fixes, and artistic calibration separate. A suspected defect or limitation can justify a minimal, isolated experiment or implementation spike within the authorized scope. Follow the architecture review, owner approval, and verification rules in [AGENTS.md](../../../AGENTS.md) and consult the [rendering contracts](../../../docs/scene-rendering.md) for affected paths. Retain an engine modification only when its benefit is demonstrated and its architectural and performance implications are understood. Avoid speculative redesigns and unrelated features. Keep experimental settings separate from production calibration. Disclose any proposed or applied changes to production calibration, release references, or regression tolerances, and follow the repository's approval procedures. Do not automatically invoke graphics-learning or unrelated skills.
