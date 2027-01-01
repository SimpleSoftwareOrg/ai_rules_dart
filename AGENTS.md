# Rules for coding agents

**No deploy waits for a time.** A deploy, a release or a merge follows an event: a finished and green change, a report
of a user, a metric. Never the clock: no quiet hours, no window, no closed days, no scheduled deploy, no hold until a
date. Do not propose such a wait, and do not build or keep code, workflows or settings for it. A start by schedule that
only catches up after a missed event holds nothing back and is fine. What may refuse a deploy or take it back is what is
seen of it: a red check, the rehearsal, health, the watch.
