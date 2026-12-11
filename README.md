# Local Ollama RAG agent

Java 21 / Spring Boot API using Ollama for chat and embeddings, PostgreSQL
pgvector for knowledge retrieval, and Spring AI tool calling for task actions.

## Run locally

Install Java 21, Docker Compose, and Ollama. In PowerShell:

```powershell
ollama pull qwen2.5-coder:1.5b
ollama pull all-minilm
# Run `ollama serve` in another terminal if Ollama is not already running.

$env:PGVECTOR_PASSWORD = 'replace-with-your-local-password'
$env:PGVECTOR_HOST = 'localhost'
$env:PGVECTOR_PORT = '5432'
$env:PGVECTOR_DATABASE = 'ai_test'
$env:PGVECTOR_USER = 'ai_test'
docker compose up -d --wait
.\gradlew.bat bootRun
```

The API binds to `127.0.0.1:8080` by default. Keep it local: there is no
authentication, tenant isolation, or authorization. `allowActions` is a caller
opt-in, not an authorization mechanism. Add authentication, per-user data
isolation, rate limiting, and approval policies before exposing this service.

Spring initializes the task and chat history tables and pgvector schema at startup. The database
role must be allowed to create tables and the extensions required by Spring AI
(vector, hstore, and uuid-ossp); the supplied local Compose user has those
permissions. For production, provision schema/extensions through migrations and
disable `spring.sql.init.mode` and `spring.ai.vectorstore.pgvector.initialize-schema`.

## Add knowledge

```powershell
$document = @{
    source = 'refund-policy'
    content = 'Customers may request a refund within 30 days. Refunds take 7 business days.'
} | ConvertTo-Json
Invoke-RestMethod -Method Post -Uri http://localhost:8080/api/ai/documents `
    -ContentType 'application/json' -Body $document
```

`POST /api/ai/documents` accepts plain text (`source`: up to 200 characters,
`content`: up to 100,000), splits it into chunks, embeds each chunk with Ollama,
and stores it in pgvector. It returns `chunkIds` with HTTP 201. Each ingestion
adds new chunks; re-ingesting the same content does not replace or deduplicate it.
There is no file upload, document deletion, or web crawling endpoint.

## Ask a RAG question

```powershell
$question = @{ message = 'How long do refunds take?' } | ConvertTo-Json
$response = Invoke-RestMethod -Method Post -Uri http://localhost:8080/api/ai/chat `
    -ContentType 'application/json' -Body $question
$response
```

Example response:

```json
{
  "conversationId": "dd4399a1-3643-4f5c-b6ad-95d69f7e11db",
  "answer": "Refunds take 7 business days. [<chunk-id>]",
  "sources": [
    { "chunkId": "<chunk-id>", "source": "refund-policy", "score": 0.87 }
  ]
}
```

The server retrieves up to five chunks using cosine similarity with a minimum
score of 0.5 and supplies them to the chat model. `sources` lists the retrieved
context, not a guarantee that every source was cited. The model is instructed to
acknowledge insufficient context rather than invent an answer.

## Continue a conversation

The first request can omit `conversationId`; the response supplies a UUID.
Send it with subsequent requests to reuse that conversation:

```powershell
$followUp = @{
    conversationId = $response.conversationId
    message = 'How many days did you say?'
} | ConvertTo-Json
Invoke-RestMethod -Method Post -Uri http://localhost:8080/api/ai/chat `
    -ContentType 'application/json' -Body $followUp
```

PostgreSQL stores the latest five completed user-and-assistant exchanges per
conversation. The model receives up to four previous exchanges plus the current
message; older exchanges are deleted after a successful response. Only the final
answer and user message are saved, not intermediate tool calls. Failed requests
are not saved, although actions may already have completed. Existing callers
that omit the ID start a new conversation each time.

Retrieval uses the current message, not conversation history, as its search
query; include the subject in follow-up questions if retrieval misses it.
Concurrent requests with the same ID can read the same earlier history and are
stored in completion order; send them sequentially if their order matters.
Conversation IDs are not authentication: anyone with an ID can access that
history, and there is no per-user isolation or automatic expiry for inactive
conversations.

## Perform task actions

```powershell
$action = @{
    message = 'Create a task called Review the refund policy'
    allowActions = $true
} | ConvertTo-Json
Invoke-RestMethod -Method Post -Uri http://localhost:8080/api/ai/chat `
    -ContentType 'application/json' -Body $action
```

Ask "List my tasks" without `allowActions` to inspect tasks. To complete one,
send its exact UUID in a message such as "Complete task <uuid>" with
`allowActions=true`. The model can also list tasks to resolve a title; it is
instructed to ask for clarification when ambiguous.

The workflow is retrieve context -> model decision -> allowlisted tool execution
-> tool result back to model -> final answer. Read-only requests expose only
`listTasks`; opting in additionally exposes `createTask` and `completeTask`.
No arbitrary SQL, shell commands, or HTTP requests are available to the model.
The agent is limited to eight tool rounds per request. Task listing returns up
to the oldest 100 tasks. Tasks persist in PostgreSQL and are shared by all callers.
Set `allowActions` explicitly for each request; it is not inherited from history.

Actions commit individually. A later model/tool failure does not roll back
earlier actions; inspect the task list before retrying to avoid duplicate task
creation. Prompt instructions reduce accidental actions but are not a security
boundary against prompt injection.

## Configuration

| Environment variable | Default |
| --- | --- |
| `OLLAMA_BASE_URL` | `http://localhost:11434` |
| `OLLAMA_CHAT_MODEL` | `qwen2.5-coder:1.5b` (must support tool calling) |
| `OLLAMA_EMBEDDING_MODEL` | `all-minilm` |
| `OLLAMA_EMBEDDING_DIMENSIONS` | `384` |
| `PGVECTOR_HOST` | Required: PostgreSQL host |
| `PGVECTOR_PORT` | Required: PostgreSQL port |
| `PGVECTOR_DATABASE` | Required: database name |
| `PGVECTOR_USER` | Required: database user |
| `PGVECTOR_PASSWORD` | Required: database password |
| `SERVER_ADDRESS` | `127.0.0.1` |

The datasource requires `pgvector.host`, `pgvector.port`, `pgvector.database`,
`pgvector.user`, and `pgvector.password` Spring properties. Spring Boot does not
automatically load `.env`; export variables in the application terminal, or set
them in the IDE run configuration. Docker Compose can read `.env` for its own
configuration. Never commit credentials.

Changing embedding model or dimensions requires a fresh compatible vector table
and re-ingestion of all documents; do not mix embeddings from different models.
Dependency failures return an error rather than a fabricated answer. Invalid
request bodies return HTTP 400. A failed operation may have already applied
earlier task actions.

## Automated checks

```powershell
.\gradlew.bat test
```

The default automated checks use mocked model/vector/JDBC boundaries and do not
require Ollama or PostgreSQL. To run the PostgreSQL history integration checks,
set `CHAT_HISTORY_TEST_URL` (JDBC URL), `CHAT_HISTORY_TEST_USER`, and
`CHAT_HISTORY_TEST_PASSWORD`; the tests use a connection-local temporary table.
Real embeddings, retrieval quality, and model tool-selection behavior depend on
the running services and selected models.
