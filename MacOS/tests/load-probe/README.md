# load-probe

A load probe for the DNS path of the system extension: it asks the machine a
fixed number of times, **at a fixed rate**, and writes down what every
question got and how long it took.

It exists because of a question that the end-to-end tests cannot answer: when
the extension is asked many names in a short time, what does the path do?

## Why not `dig`

`dig` answers one question and then waits for the next one to be typed. The
rate of the load is then decided by how fast the answers come back, so a slow
answer silently lowers the load. This probe sends the next question every
`--gap` seconds **whether the one before it has come back or not**: the load is
the same in every window, and the time each question waited is written down
per question.

## What it does

It asks the machine itself (`--ip`, the address of the machine on the
network) over UDP, port 53, and the DNS proxy of the system extension answers.
The question is a plain DNS `A` query; the reply is read out of the header
(the response code and the number of answers), which is enough to tell a
`NOERROR` from a `SERVFAIL` from no reply at all.

The names come from a pool file, one per line, `kind<TAB>name`, where the kind
is `real` or `fake`:

```
real	www.example.com
fake	r57k3jq0001z
```

The kind is only a label for the reader; the probe asks both the same way.
**Ask every name only once**: the extension keeps answers for 120 seconds
(`DNSCache.ttl`) and failures for 5 seconds, and a name that is in the cache
is answered in a couple of milliseconds without touching the network.

## Usage

```
./probe.py --ip 192.168.1.20 --pool names.txt --out results.tsv --gap 0.15
```

| | |
|---|---|
| `--ip` | the address of the machine to ask (the extension answers) |
| `--pool` | the names to ask, `kind<TAB>name` per line |
| `--out` | where the table of the questions goes |
| `--gap` | the seconds between two questions (0.15 is about 6.7 questions a second) |
| `--timeout` | how long one question may wait (20 s) |
| `--port` | the port to ask (53) |

The output is one line per question:

```
index  kind  name  rcode  status  answers  ms  sent  back  bytes
```

`ms` is how long that one question waited, `sent` and `back` are the moments
it went out and came back, both in milliseconds since the first question.

## What it was used for

The round of the 21st of November 2026 compared the two ways the extension can
walk the road that speaks TLS - the first resolver alone and then the rest, or
all of them at the same time - with two hundred questions in each window:

| | first alone, then the rest | all at the same time |
|---|---|---|
| the middle of the names that only use that road | 135.8 ms | 157.1 ms |
| the 90th percentile | 798 ms | 360 ms |
| the hardest failures | 6 | 1 |
| the cpu of the extension | 36.6 ms a question | 59.1 ms a question |
| the connections to the resolvers | 1 a question | 6 a question |

So the second way costs about 21 ms a question and more than half the cpu of
the extension, and buys a much shorter tail. The whole account of that trade,
and the share of the time the road has to be closed for it to pay for itself,
is in the diagnosis report of that round (chapter 30.49).

The full harness of that round - the bundle swap, the packet filter that
closes the road for real, the capture of the wire and the leak check - is not
part of the repository; it lives in the evidence archive of the round.
