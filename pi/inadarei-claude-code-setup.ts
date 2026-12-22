// Part of claude-code-setup. Sends each tool call of Pi to guard.sh, which starts guard.py, and obeys the answer.
// If the guard cannot run, the call continues, and the session gets one warning (ADR-43).
// It also shows the notice about a new version. The installer replaces this file: do not change it.
import { execFile } from "node:child_process";
import { homedir } from "node:os";
import { join } from "node:path";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

// Pi sets the variable also for --agent-dir. The location of this file is not correct if the file is a link.
const AGENT_DIR = (process.env.PI_CODING_AGENT_DIR || "~/.pi/agent").replace(/^~(?=\/|$)/, homedir());
const FOLDER = join(AGENT_DIR, "claude-code-setup");
const PROJECT = false; // the installer writes true for --project: this copy is in .pi/ of a project (ADR-36)
const LAUNCHER = PROJECT ? ".claude-code-setup/guard.sh" : join(FOLDER, "guard.sh"); // in the top folder of a project, or in the home folder
const REPAIR = `curl -fsSL https://raw.githubusercontent.com/inadarei/claude-code-setup/main/installer.sh | sh${PROJECT ? " -s -- --project" : ""}`;
// With a copy in the home folder and one in the project, the owner gets one question for each call.
const approved: WeakSet<object> = ((globalThis as any)[Symbol.for("inadarei-claude-code-setup")] ??= new WeakSet());

function askGuard(event: { cwd: string; [key: string]: unknown }): Promise<any> {
	return new Promise((resolve, reject) => {
		const child = execFile("sh", [LAUNCHER, "pi"], { cwd: PROJECT ? event.cwd : undefined, timeout: 10_000, killSignal: "SIGKILL" }, (error, stdout) => {
			if (error) return reject(error.killed ? new Error("it is too slow") : error);
			try {
				const answer = JSON.parse(stdout).hookSpecificOutput;
				if (!["allow", "ask", "deny"].includes(answer.permissionDecision)) throw new Error();
				resolve(answer);
			} catch {
				reject(new Error("it gave no correct answer"));
			}
		});
		child.stdin?.on("error", () => {}); // the function above gets the cause
		child.stdin?.end(JSON.stringify(event));
	});
}

export default function (pi: ExtensionAPI) {
	let warned = false; // one warning for each session
	const warn = (ctx: any, text: string) => {
		if (warned) return;
		warned = true;
		try {
			if (ctx.hasUI) ctx.ui.notify(text, "warning");
			else console.error(text);
		} catch {} // the session is replaced
	};
	const off = (cause: string) => `inadarei's Claude Code Setup: the guard is off, because ${cause}. Agents can change code and push without the usual limits. Repair: ${REPAIR}`;

	// Not async: the start of Pi does not wait. A failed check gives no output.
	pi.on("session_start", (event, ctx) => {
		warned = false;
		if (!ctx.hasUI || !["startup", "resume"].includes(event.reason)) return;
		const options = { cwd: PROJECT ? ctx.cwd : undefined, timeout: 10_000, killSignal: "SIGKILL" as const };
		execFile("sh", [LAUNCHER, "pi", "start"], options, (_error, stdout) => {
			let text = off("guard.sh is missing or damaged");
			try {
				text = JSON.parse(stdout).systemMessage; // none if the guard works
			} catch {}
			if (text) warn(ctx, text);
		});
		if (PROJECT || process.env.PI_OFFLINE === "1") return;
		execFile("python3", [join(FOLDER, "update_check.py"), FOLDER], options, (_error, stdout) => {
			try {
				const text = JSON.parse(stdout).systemMessage;
				if (text) ctx.ui.notify(text, "info");
			} catch {} // no message, an error, or the session is replaced
		});
	});

	pi.on("tool_call", async (event, ctx) => {
		let answer;
		try {
			answer = await askGuard({ tool_name: event.toolName, tool_input: event.input, cwd: ctx.cwd });
		} catch (error) {
			return warn(ctx, off(`it did not check a tool call: ${(error as Error).message.split("\n")[0]}`)); // the call continues
		}
		if (answer.additionalContext) {
			try {
				pi.sendMessage({ customType: "inadarei-claude-code-setup", content: answer.additionalContext, display: true }, { deliverAs: "steer" });
			} catch {} // no note: this must not stop the call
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
