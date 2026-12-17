// Part of claude-code-setup. Sends each tool call of Pi to guard.py and obeys the answer.
// If there is no good answer, the call is blocked. It also shows the notice about a new version. The installer replaces this file: do not change it.
// In a project, it starts .claude-code-setup/guard.sh. If the guard cannot run, the call continues, and the session starts with a warning (ADR-41).
import { execFile } from "node:child_process";
import { homedir } from "node:os";
import { join } from "node:path";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

// Pi sets the variable also for --agent-dir. The location of this file is not correct if the file is a link.
const AGENT_DIR = (process.env.PI_CODING_AGENT_DIR || "~/.pi/agent").replace(/^~(?=\/|$)/, homedir());
const FOLDER = join(AGENT_DIR, "claude-code-setup");
const PROJECT = false; // the installer writes true for --project: this copy is in .pi/ of a project (ADR-36)
// With a copy in the home folder and one in the project, the owner gets one question for each call.
const LAUNCHER = ".claude-code-setup/guard.sh"; // in the top folder of a project
const approved: WeakSet<object> = ((globalThis as any)[Symbol.for("inadarei-claude-code-setup")] ??= new WeakSet());

function askGuard(event: { cwd: string; [key: string]: unknown }): Promise<any> {
	const [command, args]: [string, string[]] = PROJECT ? ["sh", [LAUNCHER, "pi"]] : ["python3", [join(FOLDER, "guard.py"), "pi"]];
	return new Promise((resolve, reject) => {
		const child = execFile(command, args, { cwd: PROJECT ? event.cwd : undefined, timeout: 10_000, killSignal: "SIGKILL" }, (error, stdout) => {
			if (error) return reject(error.killed ? new Error("guard.py is too slow") : error);
			try {
				const answer = JSON.parse(stdout).hookSpecificOutput;
				if (!["allow", "ask", "deny"].includes(answer.permissionDecision)) throw new Error();
				resolve(answer);
			} catch {
				reject(new Error("guard.py gave no correct answer"));
			}
		});
		child.stdin?.on("error", () => {}); // the function above gets the cause
		child.stdin?.end(JSON.stringify(event));
	});
}

export default function (pi: ExtensionAPI) {
	// Not async: the start of Pi does not wait. A failed check gives no output.
	pi.on("session_start", (event, ctx) => {
		if (!ctx.hasUI || !["startup", "resume"].includes(event.reason)) return;
		const show = (level: "info" | "warning") => (_error: unknown, stdout: string) => {
			try {
				ctx.ui.notify(JSON.parse(stdout).systemMessage, level);
			} catch {} // no message, an error, or the session is replaced
		};
		const options = { cwd: PROJECT ? ctx.cwd : undefined, timeout: 10_000, killSignal: "SIGKILL" as const };
		if (PROJECT) execFile("sh", [LAUNCHER, "pi", "start"], options, show("warning")); // a warning if the guard cannot run
		else if (process.env.PI_OFFLINE !== "1") execFile("python3", [join(FOLDER, "update_check.py"), FOLDER], options, show("info"));
	});

	pi.on("tool_call", async (event, ctx) => {
		let answer;
		try {
			answer = await askGuard({ tool_name: event.toolName, tool_input: event.input, cwd: ctx.cwd });
		} catch (error) {
			if (PROJECT) return; // a guard that cannot run never blocks in a project
			return { block: true, reason: `The guard of claude-code-setup does not operate, so each tool call is blocked. Tell the owner to run the installer again. Cause: ${(error as Error).message}` };
		}
		const reason = answer.permissionDecisionReason;
		if (answer.permissionDecision === "deny") return { block: true, reason };
		if (answer.permissionDecision === "ask" && !approved.has(event)) {
			if (!ctx.hasUI) return { block: true, reason: `Pi cannot ask the owner in this mode: ${reason}` };
			if (!(await ctx.ui.confirm("Permission", reason))) return { block: true, reason: `The owner said no: ${reason}` };
			approved.add(event);
		}
		Object.assign(event.input, answer.updatedInput);
	});
}
