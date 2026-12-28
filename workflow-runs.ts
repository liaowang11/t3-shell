// T3's workflow runs as the web client's Workflows page tells them: what waits on a person
// first, then the runs under way, then the finished ones.
import {
  allWorkflowRunNodes, buildWorkflowTimeline, groupWorkflowRuns, listedWorkflowRuns, readWorkflowQuestion, withWorkflowRun,
  workflowAgentSummary, workflowAnswer, workflowReferenceLabel, workflowReferenceThreadId, workflowResultLines, workflowRunChildren,
  workflowRunLists, workflowRunNow, workflowRunState, workflowStepTime, workflowWithdrawal, type WorkflowBeat, type WorkflowRunNode,
} from "@t3tools/client-runtime/workflows";
import type { WorkflowDefinitionFiles, WorkflowQuestion, WorkflowRunDetail, WorkflowRunsSnapshot } from "@t3tools/contracts/workflow";

const flatten = (node: WorkflowRunNode): readonly WorkflowRunNode[] => [node, ...node.children.flatMap(flatten)];

/** A question to answer, with the run that asks it: that may be one the listed run invoked. */
function askView(question: WorkflowQuestion, node: WorkflowRunNode) {
  const { title, body, choices, links } = readWorkflowQuestion(question);
  return { runId: question.runId, name: question.name, run: node.run.title, title, body, choices, links,
    askedAt: question.askedAt, thread: question.thread };
}

const asks = (node: WorkflowRunNode) =>
  flatten(node).flatMap((each) => each.questions.map((question) => askView(question, each)));

function runView(node: WorkflowRunNode) {
  const { run } = node;
  const { word, tone } = workflowRunState(node);
  return { runId: run.runId, workflow: run.workflow, title: run.title || run.workflow, state: word, tone,
    now: workflowRunNow(node), startedAt: run.startedAt, updatedAt: run.updatedAt, endedAt: run.endedAt,
    canResume: run.status === "paused" && !run.retired, canCancel: run.endedAt === null };
}

export function workflowsView(snapshot: WorkflowRunsSnapshot, definitions: WorkflowDefinitionFiles | null) {
  const { runs, skipped } = listedWorkflowRuns(snapshot.runs, false);
  const groups = groupWorkflowRuns(snapshot.workflows, runs, snapshot.questions);
  const lists = workflowRunLists(groups);
  const row = (section: string) => (node: WorkflowRunNode) => ({ ...runView(node), section, questions: asks(node) });
  return {
    runs: [...lists["needs-you"].map(row("needs-you")), ...lists.running.map(row("running")),
      ...lists.all.slice(lists["needs-you"].length + lists.running.length).map(row("finished"))],
    skipped,
    unlisted: snapshot.unlisted ?? null,
    workflows: snapshot.workflows.map(({ name, triggers }) => ({ name, triggers })),
    definitions: definitions && {
      directory: definitions.directory,
      problems: definitions.problems.map(({ message }) => message),
      files: definitions.files.map(({ name, workflows, problems }) => ({ name, workflows,
        problems: problems.map(({ message, line }) => (line === undefined ? message : `line ${line}: ${message}`)) })),
    },
  };
}

/** What a step has to say: a failure, an answer, an agent's closing words or a value. */
function told(beat: WorkflowBeat): string {
  if (beat.kind === "ask") {
    const answer = workflowAnswer(beat.result);
    if (answer) return `${answer.choice}${answer.reason ? `: ${answer.reason}` : ""}${answer.answeredBy ? ` (${answer.answeredBy})` : ""}`;
    const withdrawn = workflowWithdrawal(beat.result);
    if (withdrawn) return `Withdrawn by ${withdrawn.by}${withdrawn.reason ? `: ${withdrawn.reason}` : ""}`;
  }
  if (beat.status === "failed") return beat.detail ?? "";
  if (beat.kind === "agent") {
    const { said, facts } = workflowAgentSummary(beat);
    return [said, ...facts.map(({ label, value }) => `${label}: ${value}`)].filter(Boolean).join("\n");
  }
  if (beat.kind === "sleep" && beat.status === "running") return beat.detail ?? "";
  if (beat.ahead !== undefined && beat.status === "running") return `${beat.ahead} ahead in the queue`;
  return workflowResultLines(beat.result).map(({ label, value }) => (label === null ? value : `${label}: ${value}`)).join("\n");
}

/** One run with its steps.  SNAPSHOT is the live list, which knows the questions of the runs it invoked. */
export function workflowRunView(snapshot: WorkflowRunsSnapshot, detail: WorkflowRunDetail) {
  const list = withWorkflowRun(snapshot, detail);
  const listed = allWorkflowRunNodes(groupWorkflowRuns(list.workflows, list.runs, list.questions))
    .find((node) => node.run.runId === detail.run.runId);
  const node: WorkflowRunNode = listed ?? { run: detail.run, questions: detail.questions ?? [], children: [] };
  const { run } = detail;
  const children = workflowRunChildren(node, detail);
  const { rows } = buildWorkflowTimeline({ run, steps: detail.steps, children, nowMs: Date.now() });
  const time = (startMs: number, endMs: number) => workflowStepTime(endMs - startMs, undefined, "en-US");
  return {
    // The run as it was just read may be newer than the list's.
    ...runView({ ...node, run }),
    version: run.version, retired: run.retired, resumesAt: run.resumesAt, parentRunId: run.parentRunId,
    result: workflowResultLines(run.result),
    questions: asks(node),
    steps: rows.map((row) => row.kind === "quick"
      ? { kind: "quick", name: row.steps.map(({ name }) => name).join(", "), status: "completed", time: time(row.startMs, row.endMs), told: "" }
      : { kind: row.kind, name: row.childRun?.title || row.name, status: row.status, attempts: row.attempts, time: time(row.startMs, row.endMs), told: told(row),
        thread: row.thread, childRunId: row.childRun?.runId ?? null }),
    references: detail.references.map((reference) => ({ label: workflowReferenceLabel(reference), title: reference.title,
      state: reference.state, url: reference.url, threadId: workflowReferenceThreadId(reference) })),
  };
}
