#!/usr/bin/env bun
/**
 * Prints which CI jobs a pull request needs, as `job=true|false` lines for
 * $GITHUB_OUTPUT (see ciJobs in plan.ts).
 *
 *   bun scripts/ci-jobs.ts <base>   (the commit to diff HEAD against)
 */
import { $ } from "bun";
import { ciJobs } from "./plan.ts";

const base = process.argv[2];
if (!base) throw new Error("usage: bun scripts/ci-jobs.ts <base>");
// --no-renames: a file moved out of a part still counts as a change to it.
const diff = await $`git diff --name-only --no-renames ${base} HEAD`.quiet().text();
for (const [job, needed] of Object.entries(ciJobs(diff.split("\n").filter(Boolean))))
  console.log(`${job}=${needed}`);
