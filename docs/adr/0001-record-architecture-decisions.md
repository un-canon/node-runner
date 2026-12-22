# ADR-0001: Record architecture decisions in the repository

- Status: accepted

## Context

node-runner runs as root on machines that belong to other people, and every choice in it trades isolation,
convenience and what jobs can do. Whoever changes it, a person or an agent, needs the reasons next to the code;
reasons that live only in chats are lost.

## Decision

- Technical decisions are written as `docs/adr/NNNN-title.md`, numbered with four digits, in the Nygard format: a
  status line plus the sections Context / Decision / Consequences. Sections such as Options considered may be added.
- An ADR found to be wrong is corrected first; the code does not work around it.
- Mistakes worth not repeating go into `LESSONS.md`, one rule each with its evidence.

## Consequences

- `mise run check` checks the ADR format with `tools/std-check.mjs` (rule S08).
- A change to the isolation, the network rules or the handling of the registration token starts with the ADR that
  describes it (ADR-0002, ADR-0003).
