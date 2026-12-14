# sqlleet.nvim

LeetCode-style SQL practice inside Neovim. Pick a problem, read the statement
next to your editor, write SQLite SQL, and run or submit it against the test
cases without leaving the editor.

![Problem picker](assets/picker.png)

## Features

- A catalog of SQL interview problems from LeetCode, DataLemur and
  StrataScratch, with schema, seed data, expected output and a reference
  solution for each problem.
- Fuzzy-filterable problem picker showing difficulty, source, topics, and
  solved / peeked / attempted markers with an overall progress bar.
- Two-column problem layout: the statement, example tables, expected output and
  schema on the left, your solution on the right.
- Queries run against an in-memory SQLite database through a small Python
  helper (standard library only). Saving the buffer runs case 1 immediately.
- Result tables are rendered as aligned text below your query.
- Submit checks every test case and validates columns, row order and values.
- Progress and solutions are persisted locally between sessions.
- Closing the statement, solution or result pane closes the whole problem tab.
- Highlight groups link to standard groups, so it works with any colorscheme.

![Problem view with a result table](assets/problem.png)

![All cases passed](assets/submit.png)

## Requirements

- Neovim 0.9 or newer
- `python3` with the `sqlite3` module (part of the Python standard library)
- Network access the first time the catalog is fetched

There are no Neovim plugin dependencies; everything else is built in.

## Installation

With [lazy.nvim](https://github.com/folke/lazy.nvim):

```lua
{
  "wissamsu/SqlLeet.nvim",
  cmd = {
    "SQLLeet",
    "SQLLeetList",
    "SQLLeetRandom",
    "SQLLeetNext",
    "SQLLeetSync",
    "SQLLeetRun",
    "SQLLeetSubmit",
  },
  keys = {
    { "<leader>sq", function() require("sqlleet").list() end, desc = "SQLLeet: problem list" },
    { "<leader>sQ", function() require("sqlleet").random() end, desc = "SQLLeet: random problem" },
  },
  config = function()
    require("sqlleet").setup()
  end,
}
```

The catalog is downloaded, verified against SQLite and cached the first time
you open the picker. Use `:SQLLeetSync` to refresh it later.

## Usage

| Command | Description |
| --- | --- |
| `:SQLLeet` | Open the problem picker |
| `:SQLLeetList` | Open the problem picker |
| `:SQLLeetRandom` | Open a random problem |
| `:SQLLeetNext` | Open the next unsolved problem |
| `:SQLLeetSync` | Re-download and verify the catalog |
| `:SQLLeetRun` | Run the current solution against case 1 |
| `:SQLLeetSubmit` | Run the current solution against every case |

Inside the problem tab the statement is a read-only buffer on the left and the
solution is a regular `.sql` file on the right. Saving the solution (`:w` or
`<C-s>`) runs case 1 and shows the result below the code.

| Mapping | Action |
| --- | --- |
| `<leader>sr` | Run case 1 |
| `<leader>ss` | Submit all cases |
| `<leader>sl` | Reveal the reference solution (marks the problem as peeked) |

Those mappings are buffer-local to the solution buffer. In the picker, type to
filter, use `j` / `k` or the arrow keys to move, `Enter` to open a problem and
`Esc` (or `q`) to close.

## How grading works

Submissions run every test case in a fresh in-memory SQLite database:

- Column names must match case-insensitively, including their order.
- For problems marked as ordered, rows are compared positionally; otherwise
  rows are compared as a multiset.
- Numbers are compared with a relative tolerance of `1e-6`.
- `NULL` matches `NULL`, and a trailing `00:00:00` on timestamps is ignored.
- A wrong column set, row count or value reports the first failing case and the
  mismatch.

The catalog is built from a free, MIT-licensed problem set. Its reference
solutions are mechanically translated from PostgreSQL to SQLite, and only
problems whose reference solution reproduces the expected output on SQLite for
every case are kept. Write SQLite-dialect SQL.

## Data

| Path | Contents |
| --- | --- |
| `stdpath("data")/sqlleet/catalog.json` | Verified problem catalog |
| `stdpath("data")/sqlleet/progress.json` | Solved / attempted / peeked state |
| `stdpath("state")/sqlleet/solutions/<id>.sql` | Your solutions |

Deleting the catalog file makes the plugin download it again.

## Credits

Problem data comes from
[heroldben/sql-practice-ide](https://github.com/heroldben/sql-practice-ide)
(MIT), which aggregates problems from LeetCode, DataLemur and StrataScratch.
The catalog is fetched at runtime and is not bundled with this plugin.
