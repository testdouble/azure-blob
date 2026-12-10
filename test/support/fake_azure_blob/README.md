# Fake Azure Blob service

A stand-in for Azure Blob Storage that runs in the test process and can be told to fail.
It answers the parts of the REST API the gem uses, checks credentials the way Azure does, and keeps blobs in memory.

It exists to test what Azurite and a real storage account can't show on demand:
a 503 on the third block, a connection reset in the middle of a download, an answer that never arrives after the write happened.
The fidelity tests keep it honest by sending the same requests to Azure and to the fake and comparing the answers.

Azurite stays the emulator the CI runs against. The fake is an extra.

## Run the gem's tests against it

1. Run `bin/rake test_fake`. It runs the client and Rails tests with a Shared Key, then the fault tests. It needs no Azure account and no Azurite.
2. Run `bin/rake test_fake_entra` for the client and Rails tests with Entra ID. The fake hands out the managed identity tokens and the user delegation keys.
3. Add `PERSISTENT_CONNECTIONS=true` in front of either one to run them with persistent connections.

## Write a test with a fault

The fault tests are in `test/fake`. Their test case, `FakeTestCase`, empties the fake before each test.

1. Tell the fake what goes wrong with `fake.inject(operation, fault)`.
2. Call the gem.
3. Check what happened, and which requests the fake received with `fake.operations`.

```ruby
def test_a_failed_block_stops_the_upload
  fake.inject("PutBlock", :server_busy, after: 1)

  assert_raises(AzureBlob::Http::Error) { client.create_block_blob("photo.jpg", "0123456789", block_size: 4) }

  assert_equal [ "PutBlock", "PutBlock" ], fake.operations
  assert_equal false, client.blob_exist?("photo.jpg")
end
```

Operations have their Azure names: `PutBlob`, `PutBlock`, `PutBlockList`, `PutBlockFromUrl`, `CopyBlobFromUrl`, `AppendBlock`, `GetBlob`, `GetToken`...
`:any` matches every request.

These faults answer with an Azure error and skip the operation. Pass `takes_effect: true` to run the operation first, like a write that times out after it happened.

| Fault | The client gets |
| --- | --- |
| `:server_busy` | 503 ServerBusy |
| `:internal_error` | 500 InternalError |
| `:operation_timed_out` | 500 OperationTimedOut |
| `:error` | Any error: `fake.inject("PutBlob", :error, status: 412, code: "ConditionNotMet")` |

These faults break the connection:

| Fault | What happens |
| --- | --- |
| `:reset_connection` | The connection is reset before the operation runs. |
| `:close_connection` | The connection is closed before the operation runs. |
| `:lost_response` | The operation runs, then the connection is reset. The client never learns it worked. |
| `:slow_response` | The operation runs, and the answer comes `seconds:` later (1 by default). |
| `:truncated_body` | The answer announces the whole body, sends the first `bytes:` of it, then closes the connection. |
| `:stalled_body` | Like `:truncated_body`, but the connection stays open `seconds:` before it closes. |
| `:corrupted_body` | One byte in the middle of the body is changed. |

A fault hits the next request of the operation once. Pass `times: 3` for the next three requests, or `times: :always`.
`after: 2` lets two requests through first.
`key: "photo.jpg"` only hits the requests for that blob, and takes a Regexp too.
`rate: 0.1` hits one request in ten at random, and `seed: 1` makes it hit the same ones on every run.

Other things a test can do:

- `fake.travel(3600)` moves the fake's clock an hour forward, to expire a signed URL or a token.
- `fake.limits[:copy_blob_from_url_max_size] = 10` lowers an Azure limit, to take the path for big blobs with a few bytes.
- `fake.idle_timeout = 0.1` closes idle connections, like Azure's load balancer does.
- `fake.requests` lists the requests with their status and the fault they got.

## Run it on its own

1. Start it with `bin/fake-azure-blob --container private --public-container public`. It listens on port 10000, like Azurite.
2. Point the app at it the way you would point it at Azurite: `storage_blob_host: http://127.0.0.1:10000/devstoreaccount1` with Azurite's account name and key. The script prints them.
3. Add a fault from another terminal:

   ```
   curl -X POST http://127.0.0.1:10000/_fake/faults -H "Content-Type: application/json" -d '{"operation": "GetBlob", "fault": "server_busy", "times": 2}'
   ```

4. See what it received with `curl http://127.0.0.1:10000/_fake/requests`.
5. Empty it with `curl -X POST http://127.0.0.1:10000/_fake/reset`.

The control requests are listed at the top of `control.rb`.

## Check it against Azure

The fidelity tests in `test/fidelity` send the same requests to a storage account and to the fake.
They compare the status, the headers and the body of each answer, with dates, ids and names replaced by placeholders.

1. Set `AZURE_ACCOUNT_NAME`, `AZURE_ACCESS_KEY`, `AZURE_PRIVATE_CONTAINER` and `AZURE_PUBLIC_CONTAINER`. The public container must allow anonymous reads of blobs.
2. Run `bin/rake test_fake_fidelity`. The tests write under `fake-fidelity/` and delete what they wrote.
3. When a test fails, the diff shows where Azure and the fake answer differently. Change the fake to match Azure.

Before teaching the fake something new, write a fidelity test for it and run it against Azure first.

A proxy between you and Azure can change what you see. The tests compare status codes without the reason phrase, and metadata names in lowercase, because a proxy can rewrite both.

## What it does not do

- Page blobs, leases, snapshots, versions, soft delete, access tiers and Set Blob Properties or Metadata. They answer 501 NotImplemented.
- Copy Blob is asynchronous in Azure. The fake finishes the copy before it answers.
- Workload identity (AKS) gets its token from login.microsoftonline.com, which the fake can't stand in for.
- It speaks HTTP only, no HTTPS.
- Everything stays in memory, so a big blob takes that much memory.
