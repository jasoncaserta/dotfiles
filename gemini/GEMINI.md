# Global Antigravity Rules

## Effort

- Trivial → act fast, minimal reading
- Mechanical → follow existing patterns exactly
- Complex → explore, verify and reason carefully

## Searching and reading

- Search with `rg`. It already skips git-ignored folders such as `node_modules/`.
- In large files, find the relevant lines first and read those sections.

## Editing

- Make the smallest change that solves the problem.
- Match the existing style and structure.
- Don't refactor unrelated code.

## Verifying

- When behavior is unclear, check usages and definitions instead of assuming.
- After a change, run the relevant tests or checks. Skip slow full builds unless asked.
- Syntax-check zsh files with `zsh -n <file>`. Don't source them to test.
