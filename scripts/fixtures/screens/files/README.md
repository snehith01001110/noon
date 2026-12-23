---
owner: payments
status: draft
---

# Webhook deliveries

Each event is sent to every endpoint that asked for it, **at least once**. A delivery that
fails is tried again; see [how retries work](retries.md) and `src/webhooks/retry.ts`.

![How a delivery moves](flow.svg)

## What is retried

| Answer | Retried | After |
| --- | :---: | ---: |
| `2xx` | no | |
| `408`, `429` | yes | what `Retry-After` says |
| `5xx`, or none in 10 s | yes | 1 s, doubled, up to 1 h |
| Any other | no | |

## Before the release

- [x] Wait longer after each attempt
- [x] Give up after 12 attempts
- [ ] Tell the endpoint's owner
  1. by mail, once a day
  2. in the dashboard

> A delivery keeps its ID on every attempt, so a receiver can drop the ones it has seen.

```ts
export function delay(attempt: number): number {
  return Math.min(3_600_000, 1_000 * 2 ** attempt);
}
```

The format follows [RFC 9110](https://www.rfc-editor.org/rfc/rfc9110) for *status codes*.
