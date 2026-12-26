---
tags: [dev-to-prod-promotion]
max_turns: 20
timeout_seconds: 600
allowed_tools: [Read, Glob, Grep, Skill, Write, Edit, Bash]
---

My app is on GitHub and I'm going to run it on a VPS. Set up CI/CD so a push to main runs tests, builds the image, and deploys to production after I approve it. If the new version fails its health check, it should roll back automatically. Also tell me what to set up on the VPS.
