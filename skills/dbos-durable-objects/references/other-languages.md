# TypeScript and Go

From the docs pages (not source-verified). Same model: object name + ID, key-value state, methods as workflows, no locking, partitioned queue for ordering, no delete call, state survives workflow deletion.

## TypeScript

```ts
@DBOS.durableObject('Agent')
class Agent extends DurableObject {
  @DBOS.workflow()
  async onMessage(text: string): Promise<string> { /* ... */ }
}
const agent = Agent.ref('user-42');
```

- Without decorators: `DBOS.registerDurableObject(Agent, { name: 'Agent', ... })`.
- Constructor takes no arguments. State methods are all async: `get`, `getMany`, `set`, `setMany`, `clear`, `clearAll`, `keys`, via `this.state` or `ref.state`.
- Mailbox: `await DBOS.registerQueue('agent_mailbox', { partitionConcurrency: 1 })`, then `DBOS.startWorkflow(agent, { queueName: 'agent_mailbox', enqueueOptions: { queuePartitionKey: agent.objectID } }).onMessage(text)`.
- Schedules: `DBOS.createSchedule` with `workflowFn` and `object: ref`; the method takes `scheduledAt`, `context`. Debounce: `Debouncer` with `target: Agent.ref(id)`. List: `DBOS.listWorkflows({ objectName, objectID })`.

## Go

```go
type Agent struct{ dbos.DurableObject }
func (a *Agent) OnMessage(ctx dbos.Context, text string) (int, error) { /* ... */ }

dbos.RegisterDurableObject[Agent](ctx, "Agent", nil)
dbos.RegisterObjectWorkflow(ctx, (*Agent).OnMessage, dbos.WithWorkflowName("Agent.OnMessage"))
// before dbos.Launch

agent := dbos.Ref[Agent](ctx, "user-42")        // reads no database
dbos.RunWorkflow(ctx, agent.OnMessage, "hi", dbos.WithRunObject(agent))
```

- State: `GetObjectState`, `GetObjectStates`, `SetObjectState`, `SetObjectStates`, `ClearObjectState`, `ClearAllObjectState`, `ObjectStateKeys`.
- Mailbox: `dbos.RegisterQueue(ctx, "agent_mailbox", dbos.WithPartitionConcurrency(1))`, then `RunWorkflow(..., dbos.WithRunObject(agent), dbos.WithQueue(mailbox), dbos.WithQueuePartitionKey(agent.ObjectID()))`.
- Schedules: `ObjectName` and `ObjectID` in `ScheduleSpec`. Debounce: `WithRunObject` or `WithDebounceObject`. Client: `WithEnqueueObject`.
- Unavailable on a sharded system database.
