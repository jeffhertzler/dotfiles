# Atlas source attribution

`lua/agent_review/github.lua` and `lua/agent_review/github_request.lua`
selectively adapt read-only GraphQL query fields,
review-message mapping, and asynchronous `gh` invocation from Atlas.nvim:

- Repository: https://github.com/emrearmagan/atlas.nvim
- Commit: `fb40953462ff922c1084f1338072588c6e0eb0bf`
- `lua/atlas/pulls/providers/github/api/reviews.lua`
- `lua/atlas/pulls/providers/github/api/mapper.lua`
- `lua/atlas/providers/github/client.lua`

Local adaptations: independent injected command runner; explicit hostname;
canonical threads with distinct immutable coordinates and individual replies;
pagination of both collections and nested messages; complete-response validation;
published-only filtering; cancellation; revision checks before completion.
No Atlas UI, note store, cache framework, provider registry, or write operations
are included. Maintenance is local; upstream files are not automatically synced.

## Upstream MIT license

Copyright (c) 2026 Emre Armagan <emrearmagan.dev@gmail.com>

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in
all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
THE SOFTWARE.
