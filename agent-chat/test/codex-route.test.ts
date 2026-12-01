import { codexForkStateForTest, codexSendRouteForTest, handleCodexServerMessageForTest } from "../adapters/codex";

const completedDuringDeferredDone = codexSendRouteForTest(
  { turnActive: false, currentTurnId: undefined },
  "running",
);
if (completedDuringDeferredDone !== "start") {
  throw new Error(`follow-up after completed turn must start a new turn, got ${completedDuringDeferredDone}`);
}

const activeWithoutStartedNotification = codexSendRouteForTest(
  { turnActive: true, currentTurnId: undefined },
  "running",
);
if (activeWithoutStartedNotification !== "steer") {
  throw new Error(`active starting turn must steer/wait for turn id, got ${activeWithoutStartedNotification}`);
}

const activeWithTurnId = codexSendRouteForTest(
  { turnActive: true, currentTurnId: "turn-1" },
  "idle",
);
if (activeWithTurnId !== "steer") {
  throw new Error(`active turn with id must steer regardless of session status, got ${activeWithTurnId}`);
}

const forked = codexForkStateForTest({
  turnActive: true,
  currentTurnId: "turn-source",
  activeGeneration: 42,
});
if (forked.turnActive || forked.currentTurnId || forked.activeGeneration !== undefined) {
  throw new Error(`forked codex state should not inherit active turn generation: ${JSON.stringify(forked)}`);
}

console.log("codex route assertions passed");

export {};

// A turn the server rejects up front (modelNotFound on a ChatGPT login) arrives as
// turn/completed with status "failed" and no items; the chat must show the error.
{
  const events: any[] = [];
  const sess: any = {
    id: "s1", provider: "codex", cwd: "/tmp", title: "", autoApprove: true, startOptions: {}, status: "running",
    events: [], internal: {}, emit: (evt: any) => events.push(evt), setStatus: () => {},
  };
  const srv: any = { sessionsByThread: new Map([["thread-1", sess]]), write: () => {} };
  handleCodexServerMessageForTest(srv, { method: "turn/completed", params: { threadId: "thread-1", turn: {
    id: "turn-1", status: "failed", items: [],
    error: { message: "The 'gpt-5.5' model is not supported when using Codex with a ChatGPT account.", codexErrorInfo: "modelNotFound" },
  } } });
  const kinds = events.map((evt) => evt.kind);
  if (JSON.stringify(kinds) !== JSON.stringify(["error", "done"])) {
    throw new Error(`failed turn/completed must emit error then done, got ${JSON.stringify(kinds)}`);
  }
  if (!String(events[0].message).includes("not supported")) {
    throw new Error(`error must carry the server's message, got ${JSON.stringify(events[0])}`);
  }
  const okEvents: any[] = [];
  sess.emit = (evt: any) => okEvents.push(evt);
  handleCodexServerMessageForTest(srv, { method: "turn/completed", params: { threadId: "thread-1", turn: { id: "turn-2", status: "completed", items: [] } } });
  if (JSON.stringify(okEvents.map((evt) => evt.kind)) !== JSON.stringify(["done"])) {
    throw new Error(`completed turn must emit only done, got ${JSON.stringify(okEvents.map((evt) => evt.kind))}`);
  }
}
