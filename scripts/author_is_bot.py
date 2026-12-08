"""Bot-author rule shared by factory PR metrics and pr-status.

A user is a bot when any of these hold: GitHub marks them as a bot
(is_bot is true, __typename is Bot, or type is Bot); their login ends
with [bot]; the login, compared case-insensitively, is one of the bare
known-bot names coderabbitai, dependabot, github-actions, and
software-factory-line (with or without a [bot] suffix); or that login
is in looked_up_bots (an issue-comment actor whose user.type is Bot,
matched case-insensitively with a trailing [bot] ignored).

is_bot false does not make a [bot] login, a known bare login, or a
looked-up Bot human. A missing author is not human.

scripts/factory-pr-metrics.sh and scripts/pr-status.sh both import this
module. Do not keep a second copy of the set.
"""

KNOWN_BOT_LOGINS = frozenset({
    "coderabbitai",
    "dependabot",
    "github-actions",
    "software-factory-line",
})


def login_key(login):
    # REST app logins end in [bot]. gh pr list (GraphQL) omits that suffix.
    if not isinstance(login, str) or login == "":
        return None
    key = login.lower()
    if key.endswith("[bot]"):
        key = key[:-5]
    if key == "":
        return None
    return key


def author_is_bot(author, looked_up_bots=None):
    # Missing authors are not human. is_bot false does not override a [bot]
    # login, a bare known-bot login, or an issue-comment user.type of Bot.
    if looked_up_bots is None:
        looked_up_bots = ()
    if not isinstance(author, dict):
        return True
    if author.get("is_bot") is True:
        return True
    if author.get("__typename") == "Bot":
        return True
    if author.get("type") == "Bot":
        return True
    login = author.get("login")
    if isinstance(login, str) and login.endswith("[bot]"):
        return True
    if isinstance(login, str) and login.lower() in KNOWN_BOT_LOGINS:
        return True
    key = login_key(login)
    if key is not None and key in looked_up_bots:
        return True
    if not isinstance(login, str) or login == "":
        return True
    return False
