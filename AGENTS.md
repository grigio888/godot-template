# AGENTS.md

For any game-development task, load the `router` skill first and follow the skill it points to.

**Hard rule, mandatory for every agent:** every question to the user (clarifications, decisions, approvals, open-ended questions, offers such as "Want me to...?") is asked through the interactive `question` tool with selectable options, never as plain text. A subagent without that tool returns each question with selectable options to its caller; each caller up the chain prompts it and never restates it as plain text.
