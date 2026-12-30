/* Made-up data for screenshots and tests: open index.html#demo in any browser. */
"use strict";
if (location.hash === "#demo") {
  const real = Date, shift = new real(new real().setHours(13, 20, 0, 0)) - real.now();
  window.Date = class extends real {
    constructor(...a) { a.length ? super(...a) : super(real.now() + shift); }
    static now() { return real.now() + shift; }
  };
  const at = (h, m) => new Date().setHours(h, m, 0, 0), ago = m => Date.now() - m * 6e4;
  const event = (id, name, a, b, more) => ({ id, name, start: at(...a), end: at(...b), all: false, account: "Work", join: "", ...more });
  const mail = (from, subject, minutes, read, account, bulk) => ({ from, subject, date: ago(minutes), read, account, bulk: !!bulk, id: subject });
  const agent = (source, project, status, detail, minutes, agents) => ({ id: source + project, source, project, status, detail, task: "", since: ago(minutes) / 1000, agents: agents || 0 });
  let saved = {
    settings: { calendar: true, mail: true, apps: ["Claude", "ChatGPT", "Slack", "Mail"] },
    tasks: [
      { id: "1", text: "Review the launch plan", min: 45, done: false, at: 1, start: at(15, 45), eventId: "t1" },
      { id: "2", text: "Send the vendor tracker", min: 90, done: false, at: 2 },
      { id: "3", text: "Book flights for the offsite", min: 30, done: false, at: 3 },
      { id: "4", text: "Reply to Sam Rivera", min: 15, done: true, at: 4, doneAt: Date.now() }]
  };
  const events = [event("a", "Team standup", [9, 0], [9, 30]), event("b", "Design review", [10, 30], [11, 30]),
    event("c", "Investor sync", [14, 0], [14, 45], { maybe: true }), event("d", "Pick up the car", [14, 15], [15, 0], { account: "Home" }),
    event("e", "Weekly update", [15, 0], [15, 45]), event("t1", "Review the launch plan", [15, 45], [16, 30])];
  const calls = window.demoCalls = [];
  const push = {
    calendar: () => ({ events, accounts: ["Home", "Work"], writable: [{ id: "w", name: "Calendar, Work" }] }),
    mail: () => ({ accounts: ["Home", "Work"], mails: [mail("Pat Lee <pat@example.com>", "Contract next steps", 20, false, "Work"),
      mail("Sam Rivera <sam@example.com>", "Quote for the January run", 90, true, "Work"), mail('"Park, Jo" <jo@example.com>', "Visit dates", 200, false, "Work"),
      mail("Ana Diaz <ana@example.com>", "Dinner on Friday", 260, true, "Home"), mail("Shop News <news@example.com>", "Winter sale", 30, false, "Home", true)] }),
    agents: () => ({ now: Date.now() / 1000, today: { prompts: 23, blocked_s: 2520, blocks: 6 }, sessions: [
      agent("claude", "web-app", "needs", "Allow Bash: git push origin fix/checkout-tests?", 2), agent("chatgpt", "firmware", "working", "Edit serial_port.c", 9),
      agent("claude", "image-pipeline", "working", "Bash: Run the benchmark on 40 sample clips", 12, 2), agent("chatgpt", "docs-site", "done", "The quick start is down to five steps and every link was checked.", 31)] })
  };
  const hooks = { claude: true, chatgpt: true };
  window.demo = {
    call(name, args) {
      calls.push([name, args]);
      const [kind, verb] = name.split(".");
      if (verb === "start") setTimeout(() => window.receive(kind, push[kind]()), 20);
      if (name === "save") saved = JSON.parse(JSON.stringify(args));
      if (name === "calendar.save") return { id: args.id || "new" };
      if (name === "agents") { if (args.verb !== "status") hooks[args.source] = args.verb === "install"; return { out: JSON.stringify(hooks) }; }
      if (name === "apps") return { apps: ["Claude", "ChatGPT", "Slack", "Mail", "Figma"], screens: ["Built-in Display", "Strip"], login: false };
      if (name === "badges") return { Slack: "3" };
      if (name === "brief.ready") return { ready: true };
      if (name === "brief") return { text: '```json\n{"first":"Approve the web-app push so Claude can finish.","then":["Answer Pat Lee about the contract.","Accept or decline the investor sync."],"better":"Agents waited on you 42 minutes across 6 prompts today. Allow routine git pushes in advance."}\n```' };
      return name === "load" ? saved : {};
    }
  };
}
