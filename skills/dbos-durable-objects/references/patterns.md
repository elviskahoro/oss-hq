# Patterns

All Python, verified against upstream `tests/test_durable_objects.py` unless marked *(design advice)*.

## Mailbox: one message at a time per object

```python
from dbos import DBOS, SetEnqueueOptions

mailbox = DBOS.register_queue("agent_mailbox", partition_concurrency=1)

def send(user_id: str, text: str) -> str:
    agent = Agent.ref(user_id)
    with SetEnqueueOptions(queue_partition_key=agent.object_id):
        handle = mailbox.enqueue(agent.on_message, text)   # or DBOS.enqueue_workflow("agent_mailbox", ...)
    return handle.get_result()
```

Messages to one object run in order. Different objects run in parallel. A second message to a busy object stays `ENQUEUED` until the first finishes. Register queues before `DBOS.launch()`.

Always set the partition key to `object_id`. A queue with plain `concurrency=1` serializes every object together. Calling `ref.method()` directly bypasses the mailbox, so route all writers through the queue.

## Schedules (timers, "retry tomorrow", heartbeats)

The method takes `scheduled_at` and `context`. Scheduling must target a **ref method**, not the class method, and an object schedule needs a queue and a partition key. Upstream rejects each omission:

```python
@DBOS.durable_object("Ticker")
class Ticker(DurableObject):
    @DBOS.workflow()
    def tick(self, scheduled_at: datetime, context: Any) -> None: ...

DBOS.register_queue("ticker_queue", partition_concurrency=1)
ticker = Ticker.ref("t1")
DBOS.create_schedule(
    schedule_name="ticker-t1",          # unique per schedule; include the object ID
    workflow_fn=ticker.tick,            # Ticker.tick (unbound) -> "must be scheduled on an object"
    schedule="*/5 * * * *",             # six-field cron with seconds also accepted
    context="ctx",
    queue_name="ticker_queue",          # missing -> "requires a queue_name"
    queue_partition_key=ticker.object_id,  # missing -> "needs a queue_partition_key"
)
DBOS.get_schedule("ticker-t1"); DBOS.delete_schedule("ticker-t1")
```

Delete the schedule when you delete the object. For one-shot delays ("retry tomorrow") enqueue with `SetEnqueueOptions(delay_seconds=...)` plus the partition key, or sleep inside a workflow.

## Debounce per object

```python
from dbos import Debouncer
debouncer = Debouncer.create(Agent.on_message, queue="agent_mailbox")

def on_user_typing(user_id: str, draft: str) -> None:
    agent = Agent.ref(user_id)
    with SetEnqueueOptions(queue_partition_key=agent.object_id):
        debouncer.debounce("typing", 5, agent, draft)   # key, delay seconds, ref, args
```

Each object debounces separately.

## Delete an object

No built-in delete. Cancel pending work first, otherwise a delayed or enqueued workflow recreates state after you clear it:

```python
@DBOS.workflow()
def on_delete(self) -> None:
    for wf in DBOS.list_workflows(object_name=self.object_name,
                                  object_id=self.object_id,
                                  status=["ENQUEUED", "DELAYED"]):
        DBOS.cancel_workflow(wf.workflow_id)
    self.state.clear_all()
```

Also delete the object's schedules. Deleting workflow records does not remove state.

## From outside the app

```python
client.enqueue({
    "queue_name": "agent_mailbox",
    "workflow_name": "Agent.on_message",
    "object_name": "Agent", "object_id": "user-42",
    "queue_partition_key": "user-42",
}, "hello")
```

An async client can create object schedules too. There is also a SQL enqueue function that takes an object (see upstream `test_sql_enqueue_function_takes_an_object`).

## Design guidance *(design advice)*

- **One call = one short workflow.** Put the loop outside the object: a handler enqueues turns.
- **State holds memory, not logs.** Keep conversation history compacted: keep recent turns plus a summary, move the rest to your own storage. Each `set` writes the whole value, so a growing list gets slower.
- **Group related keys** with `set_many` so readers never see half an update.
- **Read-modify-write goes through the mailbox.** A bare `state.get` then `state.set` is only safe behind the partition queue.
- **Pick the ID from the natural key**, such as a channel ID, PR number or patient ID. It must be stable and unique, and it becomes the partition key.
- **Idempotent external events.** For webhook-style objects, use the event ID as the workflow ID so a redelivery doesn't run twice (`SetWorkflowID`). A workflow ID bound to one object cannot be reused on another.
- **Steps for side effects.** LLM and API calls belong in `@DBOS.step()` methods so recovery doesn't repeat them.

## Candidate fits *(design advice)*

| Entity | ID | Methods |
| --- | --- | --- |
| Chat or Slack agent | channel or thread | `on_message`, history in state |
| Outbound caller | patient or call target | attempts, outcomes, retry schedule |
| Webhook consumer | PR or sandbox | one event = one short workflow, ordered |
| Backfill | repo or cursor | progress, rate-limit state |
| Issue claim tracker | workspace or issue | claim, heartbeat, stale-claim sweep |
