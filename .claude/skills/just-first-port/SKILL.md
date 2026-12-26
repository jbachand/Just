---
name: just-first-port
description: Port one real thing from the developer's own app onto HydraDOM, JustSDK or Just (a web view showing a page the team controls, a third-party native SDK with a browser build, logic kept in both web and Swift, a hidden web view or JSContext) so they see it working on their own problem. Use when a developer is new to Just, asks how to start, or asks whether Just fits their app.
---

# First port onto Just, JustSDK or HydraDOM

Follow [docs/FIRST_PORT.md](../../../docs/FIRST_PORT.md) step by step. Read [AGENTS.md](../../../AGENTS.md)
first if it is not already in context: it has the integration rules and the limits.

Steps, in order:

1. Find the developer's app. In a clone of Just, ask for its path. Read its dependency files and search for
   `WKWebView`, `SFSafariViewController`, `JSContext`, `evaluateJavaScript` and bundled `.html` / `.js` files.
   Read only.
2. Pick the single best candidate using the table in docs/FIRST_PORT.md, step 2. Note any "not a first port"
   case you found and why.
3. Write the proposal (what, why it fits, how you will prove it, what they will see, what could stop it, what you
   will not touch). Then stop and wait for the developer's answer. Change nothing before a yes.
4. After the yes, prove it outside their app: a page with `Demo/compare.sh` in a clone of
   https://github.com/jbachand/HydraDOM, which draws it in HydraDOM and in a `WKWebView`, with the differences listed; a script with `just-sdk --offline` (no traffic to any vendor unless the
   developer says so), showing the requests or results.
5. Integrate on a new branch in their repository, behind a switch, with the existing path still the default.
   Depend on Just (and HydraDOM for a page) by branch or revision.
6. Report the comparison, what worked, what failed and why, and one next step.
