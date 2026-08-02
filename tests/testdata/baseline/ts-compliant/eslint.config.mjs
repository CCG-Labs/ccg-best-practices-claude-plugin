// ESLint flat config, scaffolded by ts.eslint-config. Copied to
// eslint.config.mjs.
//
// `.mjs` RATHER THAN `.js`, deliberately. A flat config is ES module source,
// and `eslint.config.js` is only ES module source in a package whose
// package.json says `"type": "module"` — in a CommonJS package the same bytes
// fail to load with `Cannot use import statement outside a module`. ESLint
// resolves `.mjs` too, and `.mjs` means ESM whatever the package type is, so
// this file works in both. ts.eslint-config accepts every filename ESLint
// looks for, so a repository that prefers `eslint.config.js` still passes.
//
// THE PACKAGES BELOW ARE NOT INSTALLED BY SCAFFOLDING IT. ccg-apply writes
// files; it does not run a package manager. Before this config can run:
//
//   npm i -D eslint @eslint/js typescript-eslint
//
// ts.eslint-config asserts that a flat config exists, not that it runs — see
// references/typescript.md for why that line is drawn there.
import js from "@eslint/js";
import tseslint from "typescript-eslint";

export default [
  // Ignores first: a flat config's `ignores`-only object is global, and
  // everything after it is filtered by it. Build output and coverage reports
  // are generated files, and linting them produces findings nobody can fix in
  // the source.
  { ignores: ["dist/**", "coverage/**", "node_modules/**"] },
  js.configs.recommended,
  // A spread, because `tseslint.configs.recommended` is an ARRAY of config
  // objects rather than one object. Assigning it without the spread puts an
  // array where ESLint expects a config and fails at load time.
  ...tseslint.configs.recommended,
];
