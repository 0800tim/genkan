#!/usr/bin/env node
// Validates quiz banks against FORMAT.md.
//
//   node tools/validate-quizzes.mjs                 every bank in portal/quizzes/
//   node tools/validate-quizzes.mjs a.json b.json   just these files, wherever
//                                                   they are (used by
//                                                   bin/genkan-quiz validate,
//                                                   so a generated bank can be
//                                                   checked before it is
//                                                   installed)
//
// Exits non-zero if any bank fails.

import { readFileSync, readdirSync } from "node:fs";
import { join, dirname, basename } from "node:path";
import { fileURLToPath } from "node:url";
import { checkBank } from "../dashboard/quiz-rules.mjs";

const repoRoot = join(dirname(fileURLToPath(import.meta.url)), "..");
const quizzesDir = join(repoRoot, "portal", "quizzes");

const args = process.argv.slice(2).filter((a) => !a.startsWith("-"));
const paths = args.length
  ? args
  : readdirSync(quizzesDir)
      .filter((f) => f.endsWith(".json"))
      .sort()
      .map((f) => join(quizzesDir, f));

if (paths.length === 0) {
  console.error(`No quiz banks found in ${quizzesDir}`);
  process.exit(1);
}

let anyFailed = false;
const seenBankIds = new Map();

// The rules themselves are dashboard/quiz-rules.mjs, shared with the
// dashboard's bulk import so the two can never disagree about a bank. What is
// here is what only a FILE has: it must parse, its id must match its name, and
// no two files may share an id.
for (const path of paths) {
  const file = basename(path);
  const errors = [];
  const warnings = [];
  let bank = null;
  let bankLevels = null;            // difficulty spread, when the bank has one

  try {
    bank = JSON.parse(readFileSync(path, "utf8"));
  } catch (e) {
    errors.push(`does not parse as JSON: ${e.message}`);
  }

  if (bank) {
    const r = checkBank(bank);
    errors.push(...r.errors);
    warnings.push(...r.warnings);
    bankLevels = r.levels;

    if (typeof bank.id === "string" && bank.id !== basename(file, ".json")) {
      errors.push(`bank id "${bank.id}" does not match filename "${file}"`);
    }
    if (typeof bank.id === "string") {
      if (seenBankIds.has(bank.id)) {
        errors.push(`bank id "${bank.id}" already used by ${seenBankIds.get(bank.id)}`);
      } else {
        seenBankIds.set(bank.id, file);
      }
    }
  }

  if (errors.length === 0) {
    const ramp = bankLevels
      ? `, ramped ${bankLevels.join("/")}`
      : ", no difficulty data";
    const where = Number.isInteger(bank.year_from)
      ? `, ${bank.subject} Y${bank.year_from}${bank.year_to !== bank.year_from ? `-${bank.year_to}` : ""}`
      : "";
    console.log(`PASS  ${file} (${bank.questions.length} questions${ramp}${where})`);
  } else {
    anyFailed = true;
    console.log(`FAIL  ${file}`);
    for (const err of errors) console.log(`      - ${err}`);
  }
  for (const w of warnings) console.log(`      ! ${w}`);
}

console.log(
  anyFailed
    ? "\nSome banks failed validation."
    : `\nAll ${paths.length} banks passed.`
);
process.exit(anyFailed ? 1 : 0);
