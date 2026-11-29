When working with libraries, frameworks, or APIs — use Context7 MCP to fetch current documentation instead of relying on training data. This includes setup questions, code generation, API references, and anything involving specific packages.

The server's own instructions cover when to reach for it and the call sequence — don't restate them here. Three things they leave out: pass the user's full question as the `query` (a one-word query ranks generic results first); when resolving a library, prefer exact names and version-specific IDs if a version is in play; and cite the version in the answer, so a future reader knows which docs it came from.

If the MCP server is unavailable or returns nothing, say so and ask the user to
run `/find-docs`, which reaches the same source through the Context7 CLI. You
cannot invoke that skill yourself: it is manual-invocation only (it installs a
global npm package), so this rule stays the single automatic path.
