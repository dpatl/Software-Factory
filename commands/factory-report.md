---
description: Refresh a project's REPORT.md and its written plan reports - what changed, why, how it was tested, what needs the owner, what is next
argument-hint: "[project]"
---

## Project

Before anything else, read `factory/PROJECTS.md` and settle which ONE project
this command is for. Everything below is scoped to that project: its rows
(`project = '<project>'`), its `<project folder>` and its checks. Name the
project in every subagent prompt.

Arguments: $ARGUMENTS

## Tracing

Read `factory/TRACING.md` and follow it: open a trace with a root span
(`kind = 'command'`, `stage = 'report'`, `agent = 'orchestrator'`), one span for
the `reporter` launch, record the usage the Agent tool reports, and close both.

1. Log a span (`stage = 'report'`) and launch `reporter` with the span id and
   trace id. Give it no opportunity ids: it then writes a plan report for every
   plan of this project whose report is missing or out of date
   (`factory_plan_report_status.needs_report`), twelve at most.
2. When it replies, open a pull request from its branch titled
   `Factory report <date>`; the body is its three-line summary. Merge it when
   `auto_merge` is `true` and the pull request's checks pass; otherwise leave it
   open.
3. Show the owner the three-line summary, the link to `<project folder>/REPORT.md`,
   and the plan reports written (opportunity, kind, headline). If plans still
   need a report, say how many and that running this command again writes them.
