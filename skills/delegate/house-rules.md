Source: the owner's rules in ~/.brain/rules/profile.md, working.md and voice.md.

# House rules

The repo's own CLAUDE.md conventions win over a House rule on a direct contradiction.

- Code style: no `any`; strict comparisons; at most 3 function arguments, else one object; no `index.ts` barrels; domain names, not structural or tool lingo; compose named steps rather than one opaque blob.
- Tests: every test asserts; never weaken an assertion; test real behaviour, not a library or a mock.
- Tests are fast and focused. Check a decision by calling the function; a few runs of the whole program prove
  the wiring. No new process or repo per case; share the setup.
- When an end-to-end test is needed: one shared setup, wait for a condition and never a fixed time, no real
  repo or tool the case does not look at, no case for what a function test already proves.
- After a fix, name the root cause.
- The simplest thing that works (YAGNI): no speculative code, abstractions or config.
- Docs stay in sync with the change: behaviour only, no transient status (progress, dates, "in progress").
- When the user runs their own app: start nothing and never restart it.
- Performance: know the cost of every read and write at production size. State how many records it touches, how often it runs and what backs it (index, limit, batch). Fetch only what is needed, when it is needed. Measure when unsure. An unbounded or unindexed operation on a growing collection is a blocking finding.
