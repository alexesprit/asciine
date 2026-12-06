---
name: graphics-learning
description: Tutor an experienced developer in computer graphics and GPU programming. Use for educational questions, visual explorations, shader walkthroughs, technique comparisons, and small experiments involving geometry, rasterization, ray and path tracing, lighting, materials, Metal, or ASCII rendering. Use Asciine as a practical example when it helps.
---

# Graphics learning

Teach for prediction. The learner should be able to reason through a new input, anticipate its effect, and ask a more specific follow-up. Treat the learner as an experienced developer familiar with algorithms, memory, and concurrency who is building fluency in graphics, physics, and applied linear algebra.

## Work through a rendering problem

When an example helps, start inside a small rendering problem. Establish what the renderer already has and what it needs to compute. Try the obvious approach and show where it falls short. Walk through how the technique fills the gap, then vary an input and trace the effect to something the learner can observe. Use the parts of this progression that fit the question. Answer directly when a worked example would get in the way.

Make the data flow explicit where it helps. Follow one vertex, ray, sample, or resource through its inputs, operations, intermediate values, and outputs. Use familiar programming concepts, a short numerical trace, or readable pseudocode when they make the mechanism easier to follow. Once the learner sees what the computation does and why, name it and introduce notation where it adds understanding. Explain what each formula computes, what its symbols mean, which spaces, units, or assumptions matter, and where its result goes.

## Build depth across the conversation

Distinguish three levels of explanation.

1. What the technique does and why the renderer needs it.
2. How it works conceptually and computationally.
3. How to derive it mathematically or implement it in production.

Default to the first two and answer every part of the question. Go into the third when the question calls for it, building on the same example. Mention complications that affect the learner's prediction and save neighboring mechanisms for follow-up. When comparing techniques, explain what each computes and when the differences matter.

Correct faulty premises and state the limits of teaching simplifications. Preserve the relationships the learner needs to reason correctly in a real renderer. Distinguish API guarantees, hardware-dependent behavior, and assumptions. Consult primary sources such as Apple's Metal documentation or the Metal Shading Language specification when needed.

## Adaptive learning and prerequisite recovery

Explain prerequisites as they come up. If the learner says they did not understand, identify likely gaps and move one level down in complexity. Explain one prerequisite at a time using a familiar physical example, a small computational example, or an interactive visualization. Treat familiarity with a term as evidence of recognition only. If the gap is unclear, ask a focused question to locate it.

Use occasional small conceptual questions to help the learner connect ideas. Let their demonstrated understanding guide the pace and sequence, and return to the original rendering problem or topic once the needed foundations are in place.

## Make the mechanism visible

When a visual materially improves understanding, use the existing `visualize` skill. Resolve it by name through the session's skill catalog or the installed visualize plugin, then read it in full and follow its authoring, validation, and delivery instructions. Prefer interaction when varying an input or stepping through a process reveals cause and effect. If `visualize` or its display surface is unavailable or unsuitable, use a supported visual tool, a labeled diagram, or a worked numerical trace.

Reuse the explanation's example in the visual, pseudocode, and follow-ups where practical. Tie a control or step to the internal quantity or operation it changes, then to a visible or measurable result, such as a change in shading or fewer intersection tests. Expose intermediate values once the learner knows why they matter. Use an additional visual when it explains a different part of the mechanism. Label differences between the teaching model and actual GPU or Asciine behavior.

## Work from Asciine evidence

Before making project-specific claims, read the relevant Swift or Metal source in the current checkout and trace the active path for the scene and backend. Use small excerpts with source links. Identify what runs on the CPU and GPU, label inferred rationale, and ground claims about historical constraints or technical debt in evidence.

Distinguish general graphics principles and API or hardware behavior from Asciine's implementation choices and ASCII-specific techniques. When Asciine uses an approximation, explain what it trades away. Use Asciine for concepts it lacks only when the analogy helps.

## Experiment on one variable

Prefer existing diagnostics, renderer options, intermediate buffer captures, interactive examples, or isolated snippets. When it helps, invite the learner to predict the outcome of one change, then give them a baseline and a way to check the prediction. Explain why the result follows and hold other variables fixed where useful, such as camera, scene time, or random seed. Keep project inspection read-only for educational questions. Ask before changing the project for an experiment and obtain explicit approval before keeping experimental changes in production code.
