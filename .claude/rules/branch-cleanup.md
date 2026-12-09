# Слетите branch-ове и worktree-та се чистят навреме (Иван, 2026-12-05)

Важи за всеки, който работи тук с Claude Code, и без личните настройки на Иван. Worktree-тата на агентите пълнят
диска (тук всяко носи и submodule-ите `ThirdParty/ghostty`, `ThirdParty/zmx`, `Resources/git-wt`).

## Base и дълготрайни branch-ове

- Base на fork-а е `idachev-supacode` (на `origin`). Слято значи слято в `origin/idachev-supacode`.
- Никога не се трият: `idachev-supacode`, `main`, текущият checkout, `captain-run-*`, `captain-base-*`, нищо на
  `upstream`.

## Кога

- Worktree за тест или проверка: веднага щом проверката свърши.
- Твоят branch и неговото worktree: веднага след merge в `idachev-supacode` и push към `origin`.
- В края на captain run (неговият `cleanup-run.py`) и преди handoff.
- Чуждите остатъци: в началото на сесия, или когато `.claude/worktrees` има повече от ~10 worktree-та.

## Какво

- Локални branch-ове от `git branch --merged origin/idachev-supacode`: `git branch -d` от base checkout-а, никога `-D`.
- Чисти worktree-та под `.claude/worktrees/`, чийто HEAD е в `origin/idachev-supacode` (или detached с HEAD в remote
  branch): първо worktree-то, после branch-ът му, накрая `git worktree prune`.
- Submodule-ите карат `git worktree remove` да откаже. Тогава, след проверките отдолу, е позволено
  `git worktree remove --force <path>` (виж `.agent-memory/git-worktree-submodules.md`).

## Никога

- Неслята или непушната работа; worktree с промени.
- Worktree с untracked или ignored файлове, различни от възстановими папки (`.build`, `node_modules`, `.wrangler`,
  `dist`): `git worktree remove` трие ignored файловете тихо. Провери с
  `git --no-optional-locks status --porcelain --ignored --untracked-files=all` и изброй останалото за Иван.
  `tmp/claude-logs/` се копира навън преди триене.
- Worktree, в което работи процес (`command lsof -d cwd`).
- **Чисто и слято не значи неизползвано:** нов writer worktree стои на върха на base и изглежда слят, затова чужди
  неща, променени през последните 24 h, само се изброяват.
- Заключени worktree-та (Supacode заключва своите) и тези извън `.claude/worktrees` само се изброяват, с размера им.
- В captain run важи неговото R10: чуждите остатъци отиват в `queue.md`.

## Отчет

Един ред: `branches −N, worktrees −M, X GB freed` (`command du -sh .claude/worktrees` преди и след), после всяко
оставено нещо с причината.
