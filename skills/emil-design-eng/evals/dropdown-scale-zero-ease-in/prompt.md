---
tags: [emil-design-eng]
max_turns: 15
timeout_seconds: 600
allowed_tools: [Read, Glob, Grep, Skill]
---

Review the open animation on our dropdown menu and tell me what to change:

```css
.dropdown {
  transform: scale(0);
  transition: all 300ms ease-in;
}
.dropdown[data-open] {
  transform: scale(1);
}
```
