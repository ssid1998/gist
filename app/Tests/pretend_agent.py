"""Answers gist's pretend-OpenBot requests with made-up notes, for clicking through the test app.
Usage: pretend_agent.py <pretend home>. Create <home>/agent-hold to make it stay silent."""
import json, os, sys, time

home = sys.argv[1]
NOTES = {
    "hinglish": ("Client demo preparation", "Ravi opened with the client demo. The client had asked about next week, and the group settled on Friday. The test report is still outstanding and Ravi will send it by tomorrow evening.\n\nKabir raised the new payment feature; because its gateway is still on staging, it will not be shown in this demo. Kabir also noted that the Hindi font sometimes breaks on the login screen and agreed to fix it before the demo.\n\nAnita will call the client on Monday to confirm the agenda. Which server the demo will run on is still undecided until the cost is known.",
                 [("The demo takes place on Friday.", [3]), ("The payment feature is left out of this demo.", [6, 7])],
                 [("Send the test report", "Ravi Sharma", "tomorrow evening", [5]), ("Call the client to confirm the agenda", "Anita Verma", "Monday", [8]), ("Fix the Hindi font bug on the login screen", "Kabir Khan", "Wednesday", [9, 11])],
                 [("Rehearse the demo once on the server that will actually be used.", [12]), ("Prepare a short slide on when payments will be ready, in case the client asks.", [6])]),
    "release": ("Beta release plan for the booking app", "The meeting was about the beta release of the booking app. Marek reported that users are logged out after a password change and agreed to fix this before the beta.\n\nA proposal to move the database to a managed cloud service was rejected as too risky before a release, and PDF export was postponed. The team set the release for Friday the twelfth of December.\n\nThe price after the beta is not decided; it waits for the interview results. The launch demo will be online only.",
                [("The database is not moved for this release.", [7]), ("PDF export is left out of the beta.", [9]), ("The beta ships on Friday 12 December.", [11, 12])],
                [("Fix the login bug", "Marek Zielinski", "before the beta", [4]), ("Send the test plan to the team", "Priya Nair", "Wednesday", [14]), ("Summarise the five user interviews", "Lena Vogt", "next Monday", [23])],
                [("Test password changes on every platform before shipping.", [2])]),
    "budget": ("Website budget approval", "The group discussed the budget for the new website and approved the agency's estimate of twelve thousand euros.\n\nSofia will review the contract and Jonas will return the signed offer. A new newsletter was rejected for this year. The hosting provider is still open; Emre will collect three offers.",
               [("The budget of 12,000 euros is approved.", [3]), ("No new newsletter this year.", [8])],
               [("Review the contract", "Sofia Klein", "15 December", [6]), ("Send the signed offer to the agency", "Jonas Weber", "Monday", [10]), ("Collect three hosting offers", "Emre Yildiz", "Thursday", [13])],
               [("Compare the hosting offers on cost for the first two years.", [11])]),
}

def pick(lines):
    text = " ".join(lines)
    if "demo" in text and "शुक्रवार" in text: return NOTES["hinglish"]
    if "booking app" in text: return NOTES["release"]
    if "Website" in text or "website" in text: return NOTES["budget"]
    return ("Pretend check-in", "A short made-up check-in with two speakers.", [], [], [])

while True:
    requests = os.path.join(home, "cloud-notes", "requests")
    if os.path.isdir(requests) and not os.path.exists(os.path.join(home, "agent-hold")):
        for name in os.listdir(requests):
            target = os.path.join(home, "openbot-answers", name[:-5])
            if not name.endswith(".json") or os.path.exists(target):
                continue
            time.sleep(float(os.environ.get("AGENT_DELAY", "2")))
            try:
                request = json.load(open(os.path.join(requests, name), encoding="utf-8"))
            except (OSError, ValueError):
                continue
            title, summary, decisions, actions, ideas = pick(request["transcript"])
            answer = {"requestId": request["requestId"], "transcriptHash": request["transcriptHash"], "model": "pretend-model", "title": title,
                      "checkpoints": [l.split()[1] for l in request["transcript"] if l.startswith("CHECKPOINT ")], "summary": summary,
                      "decisions": [{"text": t, "lines": l} for t, l in decisions],
                      "actions": [{"text": t, "owner": o, "due": d, "lines": l} for t, o, d, l in actions],
                      "suggestions": [{"text": t, "lines": l} for t, l in ideas]}
            with open(target, "w", encoding="utf-8") as handle:
                json.dump(answer, handle, ensure_ascii=False)
    time.sleep(1)
