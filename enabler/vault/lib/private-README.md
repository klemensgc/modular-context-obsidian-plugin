# _private

Not tracked by git (see `.gitignore`) and never linked from the wiki.

What goes here: money (salaries, prices you pay, account balances), health, evaluations of people, passwords and keys you need to keep somewhere, anything you would not want in a note someone else might see.

Layout, when you need one: `_private/people/{slug}.md` for private notes about a person, `_private/events/` for sensitive events.

If an agent finds a secret while reading your files, it stops reading that file, does not quote it and tells you which file it was. It does not copy the secret here either.
