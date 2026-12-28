// Local only. Pipe in First Worker's read-only inspection of this same private folder.
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { isDeepStrictEqual as same } from "node:util";

try {
  const folder = process.argv[2];
  const read = name => JSON.parse(readFileSync(join(folder, name), "utf8"));
  const { mode, recordedStatus, hostedResult, runId } = JSON.parse(readFileSync(0, "utf8"));
  const { name, status, scope, versionId } = read("deployed.json");
  const { JOBS_WORKSPACE_ID: workspaceId, JOBS_PROJECT_ID: projectId } = process.env;
  if (mode !== "local" || recordedStatus !== "accepted" || hostedResult !== "unverified" ||
      typeof runId !== "string" || !/^run_[a-f0-9]{32}$/.test(runId) ||
      name !== "measure" || status !== "active" || !/^ver_[a-f0-9]{32}$/.test(versionId) ||
      scope.environment !== "development" || scope.backend !== "aws" ||
      scope.baseUrl !== "https://primitivesystems.dev" ||
      !/^ws_[a-f0-9]{32}$/.test(workspaceId) || !/^prj_[a-f0-9]{32}$/.test(projectId) ||
      scope.projectId !== projectId ||
      (scope.workspaceId !== undefined && scope.workspaceId !== workspaceId) ||
      !same(read("result.json"), { trials: 10000, stockouts: 623, totalShortfall: 9774 })) {
    throw Error();
  }
  console.log(JSON.stringify({ workspaceId, projectId, versionId, runId }));
} catch {
  console.error("No matching saved forecast. Check the original request. Do not submit again.");
  process.exitCode = 1;
}
