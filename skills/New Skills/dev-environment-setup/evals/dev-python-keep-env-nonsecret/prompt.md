---
tags: [dev-environment-setup]
max_turns: 20
timeout_seconds: 600
allowed_tools: [Read, Glob, Grep, Skill, Write, Edit, Bash]
---

My FastAPI app uses Postgres and Redis. I've been keeping everything in this .env file. Set up Docker Compose for dev the proper way. Keep the .env for the settings that are fine there, and move the real passwords out.
Input files: .env
