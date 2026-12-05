# elviskahoro/pullfrog

Reviews a pull request with Pullfrog through the Vercel AI Gateway (first healthy model of an ordered list; later models are fallbacks only when one is down). It fails unless the `{approve, summary}` verdict approves, and it posts nothing on the PR.

The caller passes the `code-review` vault values as parameters (`gateway-models`, `gateway-api-key`, `github-token`), because a package cannot read vaults itself.

The caller owns the trigger, the `pullfrog-approval` status check, the same-repo `if:` and the concurrency pools. See `.rwx/pullfrog.yml`.

Parameters: `repository`, `pr`, `pullfrog-ref` (fork ref built and run instead of npm) and `review-guidelines`.
