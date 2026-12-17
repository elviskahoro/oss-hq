# Testing, state evolution, operations

## Testing

Upstream's pattern (`tests/conftest.py`, `tests/test_durable_objects.py`): destroy and re-create DBOS per test, launch it, define the object inside the test, then call it.

```python
@pytest.fixture
def dbos(config):
    DBOS.destroy(destroy_registry=True)
    d = DBOS(config=config)
    DBOS.launch()
    yield d
    DBOS.destroy(destroy_registry=True)
```

Useful assertions seen upstream:

- **Replay**: re-execute a workflow by ID. Reads return recorded values and writes are skipped. `DBOS.list_workflow_steps(wfid)` shows steps named `DBOS.objectState.get`, `.set`, `.setMany`, `.clear`, `.clearAll`, `.keys`.
- **Mailbox ordering**: use `threading.Event`s so a1 starts, b1 starts alongside, and a2 stays `ENQUEUED` until you release a1.
- **Registration errors**: `Undecorated.ref("x")` -> "must be decorated"; `Rules()` -> "cannot be constructed directly"; `ref("")` -> "non-empty string"; second registration of a name -> "Duplicate registration".
- **Recovery**: a dequeued workflow rebuilds its object by calling `__init__`; a failing `__init__` fails the workflow. Test that `__init__` is cheap and safe to re-run.
- **Fork**: `DBOS.fork_workflow(wfid, step)` keeps `object_name` and `object_id` on the status.

Run your own tests with a throwaway Postgres or SQLite file. Don't point tests at production state.

## State evolution *(design advice, not covered by upstream docs)*

Short workflows rarely span deploys, but **state outlives every deploy**. Treat the value stored under each key as a persisted schema.

- Add fields with defaults and read with `.get(key, default)`. Never assume a key exists.
- Store a `schema_version` key, or version inside the value, and upgrade lazily at the top of the workflow.
- Rename a key in two steps: write both, switch reads, then clear the old one.
- Never rename the object name or reuse it for a different class.
- Custom serializers: `serialization_type` can be set per object (`@DBOS.durable_object(name, serialization_type=...)`) or per write. Upstream tests cover custom-serializer replay. Pick the format before data exists.

## Operations

- **Observe**: `DBOS.list_workflows(object_name=..., object_id=...)` is indexed. Use it for a per-object activity view and for backlog (`status=["ENQUEUED"]`).
- **Backlog is the health signal.** A stuck message blocks every later message to that object. Alert on old `ENQUEUED` entries per partition key.
- **Poison messages**: a workflow that keeps failing holds the mailbox. Bound retries on the workflow and cancel via `DBOS.cancel_workflow` *(design advice; check the retry options in your DBOS version)*.
- **System DB**: object state lives in the DBOS system database. Back it up with the rest of the app. Deleting workflows does not remove it (docs), so check retention settings before assuming state is pruned. Renaming the application moves state.
- **Sharding**: refused. Registration after a sharded launch raises.
- **Lifecycle**: ref creation reads no database. Instances exist once a method runs or state is written, so "does this object exist?" means "does it have state or workflows".
