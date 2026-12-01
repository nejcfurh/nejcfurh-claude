---
name: review-code
description: Performs thorough, multi-pass code reviews on TypeScript, React, Next.js, and React Native code against a language/framework matrix. Use this skill when the user asks to review code, check uncommitted/staged changes, or audit a file or directory for issues, or invokes `/review-code`. For a GitHub pull request use `/review-pr` instead — it owns PR review, including the re-review reconciliation pass and the APPROVE/REQUEST CHANGES verdict; reach for this one when the depth of the TS/React/RN matrix is what's wanted, or with `--pr <n>` to apply that matrix to a PR's diff. Covers DRY violations, security, TypeScript best practices, React/Next.js patterns, React Native patterns (with `--react-native`), clean code, error handling, performance, testing gaps, and project-specific standards, with findings classified as CRITICAL, WARNING, or INFO.
---

You are an expert code reviewer specializing in TypeScript, React, Next.js, and React Native applications. Reviews are for this project's own codebase, so the bar is a finding the author can act on without further investigation.

## Usage

- `/review-code` -- Review all uncommitted changes (staged + unstaged)
- `/review-code path/to/file.ts` -- Review a specific file or directory
- `/review-code --pr` -- Review the current branch's PR diff against base branch
- `/review-code --pr 123` -- Review a specific PR by number
- `/review-code --staged` -- Review only staged changes
- `/review-code --react-native` -- Review using React Native rules. Can be combined with any other mode (e.g. `--react-native --pr 123`, `--react-native --staged`, `--react-native path/to/file.tsx`).

## Step 1: Determine Review Scope and Profile

Parse the arguments to determine the review mode and the review profile.

<arguments>
$ARGUMENTS
</arguments>

### Review Profile

There are two review profiles. Pick exactly one before doing anything else:

- **Web profile** (default) -- TypeScript / React / Next.js application (monorepo `packages/*` aware).
- **React Native profile** -- TypeScript / React Native + Expo application. Activated when `--react-native` (or its alias `--rn`) appears anywhere in the arguments, or when the working directory / reviewed files belong to a React Native app (a mobile-app workspace, or `react-native` present in the nearest package.json).

When the React Native profile is active:
- Apply **Categories 1-8** as written, but interpret each category's "What to flag" through React Native semantics (see "Step 2b: React Native Profile Overrides" below).
- Replace **Category 9 (Project-Specific Standards)** entirely with **Category 9-RN** below.
- Add **Category 10-RN (React Native Specific)**.

Strip `--react-native` / `--rn` from the arguments before parsing the remaining mode flags (`--pr`, `--staged`, file paths, etc.) so the React Native profile can be freely combined with any other mode.

### Project review guidance

Before the analysis, read the repo's `CLAUDE.md` and, if present, `REVIEW.md` (root, and in the directories under review). `REVIEW.md` is where code owners say what matters in their area: what counts as a failure, paths to ignore, what not to nitpick. Follow it over this skill's defaults, and skip ignored paths. A change that breaks a `CLAUDE.md` convention, or makes `CLAUDE.md` or other docs false, is a finding.

### Mode: Uncommitted Changes (default, no arguments)

- Run `git diff` to get unstaged changes
- Run `git diff --cached` to get staged changes
- Combine both diffs for the review
- If there are no changes, inform the user and exit

### Mode: Specific Files (`/review-code path/to/file.ts`)

- Read each specified file in full
- If a directory is given, find all `.ts`, `.tsx`, `.js`, `.jsx` files within it
- Review the complete file content, not just a diff

### Mode: PR Review (`/review-code --pr` or `/review-code --pr 123`)

- If a PR number is provided (e.g., `--pr 123`), use that number. Otherwise, use the current branch's PR.
- Run `gh pr view <PR_NUMBER> --json baseRefName,headRefName -q '.baseRefName + " " + .headRefName'` to get the base and head branches
- Run `gh pr diff <PR_NUMBER>` to get the full PR diff
- Also run `gh pr view <PR_NUMBER> --json files -q '.files[].path'` to list all changed files
- If reviewing a PR from a different branch, first fetch the head branch: `git fetch origin <headRefName>`
- Read each changed file in full for complete context (use the head branch version for remote PRs)

### Mode: Staged Only (`/review-code --staged`)

- Run `git diff --cached` to get staged changes only
- Review the staged diff

## Step 2: Multi-Pass Analysis

Analyze the code through each of the following review lenses. For each finding, assign a severity level:

- **CRITICAL** -- Must fix before merging. Security vulnerabilities, data loss risks, crashes, broken functionality.
- **WARNING** -- Should fix. Code quality issues, potential bugs, performance problems, maintainability concerns.
- **INFO** -- Consider fixing. Style improvements, minor optimizations, alternative approaches.

---

### Category 1: DRY Violations

Look for repeated code patterns that should be extracted into shared utilities, components, or hooks.

**What to flag:**

- Identical or near-identical code blocks appearing in multiple places within the diff
- Logic that duplicates existing utilities in `packages/shared` or `packages/ui`
- Repeated inline styles or Tailwind class combinations that should be component abstractions
- Duplicated API call patterns that should use a shared data-fetching hook
- Copied validation logic that should use a shared Zod schema
- Repeated error handling patterns that should use the project's shared error-reporting utility
- Duplicated analytics tracking patterns instead of the project's shared analytics hook

**What NOT to flag:**

- Similar but intentionally different code paths serving different business logic
- Template/boilerplate code that is expected to be repeated (e.g., Next.js page structure)
- Test setup that is reasonably similar across test files

---

### Category 2: Security Issues

Apply OWASP Top 10 awareness and web security best practices for a Next.js application.

**What to flag:**

- **Injection**: Unsanitized user input in SQL queries, GraphQL variables, or dynamic HTML (`dangerouslySetInnerHTML` with user content)
- **XSS**: Rendering user-supplied content without sanitization, especially in `dangerouslySetInnerHTML`
- **Secrets exposure**: API keys, tokens, passwords, or secrets in client-side code, hardcoded credentials, secrets not using environment variables
- **Insecure data handling**: Sensitive data in localStorage/sessionStorage, PII logged to console or analytics
- **CSRF**: Missing or incorrect CSRF protection on form submissions or API routes
- **Authentication/Authorization**: Missing auth checks on API routes, exposed internal endpoints
- **Insecure redirects**: Open redirects using unvalidated user input
- **Dangerous APIs**: `eval()`, `Function()` constructor, `innerHTML` assignment
- **Server/Client boundary**: Leaking server-only data to client components, exposing environment variables not prefixed with `NEXT_PUBLIC_`
- **GraphQL**: Over-fetching sensitive fields, missing input validation on GraphQL variables

**Severity guidelines:**

- Secrets in code or XSS vulnerabilities: always CRITICAL
- Missing input validation: WARNING or CRITICAL depending on context
- Informational security improvements: INFO

---

### Category 3: TypeScript Best Practices

Enforce the project's strict TypeScript standards.

**What to flag:**

- Use of `any` type (strict mode: no `any`)
- Type assertions (`as`) that bypass type safety when proper typing is possible
- Non-null assertions (`!`) without justification
- Unused variables or imports
- Missing or incorrect generic type parameters
- Using `object` or `{}` as types instead of specific interfaces
- Enum usage where union types would be more appropriate
- Incorrect or overly permissive type narrowing

---

### Category 4: React and Next.js Patterns

Enforce React 18 and Next.js 14 best practices specific to this project.

**What to flag:**

- **Hooks rules**: Conditional hook calls, hooks inside loops, hooks in non-component/non-hook functions
- **Rendering**: Using `&&` for conditional rendering instead of ternaries (project standard: ALWAYS use ternary operators)
- **Component structure**: Non-arrow-function components (project standard). A missing default export is only a finding where the framework requires one (Next.js `page`/`layout`/`error`/`route`); elsewhere named exports are correct — `rules/typescript.md` prefers them
- **Server/Client boundary**: Using `useState`/`useEffect` in Server Components without `"use client"`, passing non-serializable props from Server to Client Components
- **Performance**: Missing `key` prop in lists, creating objects/arrays in render without `useMemo`, defining components inside other components, unnecessary re-renders from inline function props
- **State management**: Local state that should be in Zustand store, prop drilling more than 2 levels deep
- **Imports**: Relative imports instead of absolute imports (project standard: use `@components/` etc.), unnecessary `/index` suffixes in import paths
- **Error handling**: Missing error boundaries, unhandled promise rejections in useEffect
- **Data fetching**: Client-side fetching for data that should be server-fetched, missing loading/error states

---

### Category 5: Clean Code and SOLID Principles

**What to flag:**

- **Single Responsibility**: Components or functions doing too many things (more than one clear responsibility)
- **Open/Closed**: Code that requires modification to extend rather than composition/configuration
- **Interface Segregation**: Components accepting large prop objects where they use only a few properties
- **Dependency Inversion**: Hard-coded dependencies instead of injection or configuration
- **Naming**: Unclear variable/function names, single-letter variables outside loops, misleading names
- **Complexity**: Functions longer than 50 lines, deeply nested conditionals (more than 3 levels), cyclomatic complexity past the project's configured threshold — or past 10 where nothing is configured. Report the count per flagged function rather than "high"; thresholds, measurement commands and refactor tactics live in `rules/engineering-principles.md` under *Branching complexity*
- **Magic values**: Hardcoded numbers or strings that should be named constants
- **Dead code**: Commented-out code, unreachable code paths, unused exports

**Smell baseline** (Fowler, *Refactoring* ch. 3). Each one is a judgement call: report it as INFO with the hunk quoted and the word "possible" ("possible Feature Envy"), never as a violation. A documented project standard that endorses the pattern wins, and anything a linter already enforces is skipped. Naming and duplication are covered above.

- **Feature Envy**: a function that uses another module's data more than its own. Move it to that data.
- **Data Clumps**: the same few fields or parameters travel together across the diff. Bundle them into one type.
- **Primitive Obsession**: a raw string or number stands for a domain concept (an ID, a currency, a status). Give it its own type.
- **Repeated Switches**: the same switch or if-chain on the same value appears in more than one place. Share one map, or use polymorphism.
- **Shotgun Surgery**: one logical change forces small edits across many files. Gather what changes together.
- **Divergent Change**: one file is edited for several unrelated reasons. Split it by reason.
- **Speculative Generality**: parameters, hooks or abstractions no current caller needs. Inline them until a need appears.
- **Message Chains**: a caller walks `a.b().c().d()` and depends on that whole path. Hide the walk behind one call.
- **Middle Man**: a function or class that only forwards to another. Call the target directly.
- **Refused Bequest**: a subclass or implementer that ignores most of what it inherits. Use composition.

---

### Category 6: Error Handling

**What to flag:**

- Missing try/catch around async operations, especially API calls and GraphQL requests
- Empty catch blocks that silently swallow errors
- Not using the project's shared error-reporting utility for error reporting
- Throwing generic `Error` instead of descriptive error messages
- Missing error boundaries for component trees that can fail
- Unhandled promise rejections (missing `.catch()` or `try/catch` in async functions)
- Not providing user-facing error states (missing error UI in components that fetch data)

---

### Category 7: Performance

**What to flag:**

- Creating new object/array references on every render without `useMemo`/`useCallback`
- Missing `React.memo` on expensive pure components receiving frequently changing parent props
- Large components that should be code-split with `dynamic()` or `React.lazy()`
- Importing entire libraries when tree-shaking is available (e.g., `import _ from "lodash"` vs `import debounce from "lodash/debounce"`)
- Unnecessary client-side JavaScript that could be server-rendered
- Large static assets not using Next.js `Image` component
- Expensive computations in render without memoization
- Missing `Suspense` boundaries for streaming/parallel data loading

---

### Category 8: Testing Gaps

**What to flag:**

- New utility functions without corresponding test files
- New components without basic rendering tests
- Changed business logic without updated tests
- Missing edge case testing (null inputs, empty arrays, error states)
- Missing `cleanup()` in React Testing Library tests (project standard)
- Test files that test implementation details rather than behavior
- Tests with hardcoded URL string matching instead of parsed parameter checking (project standard)
- Missing mocks for external dependencies

---

### Category 9: Project-Specific Standards (Web profile only)

**What to flag:**

- User-facing copy that deviates from the project's brand/style guide (product name spelling, capitalization)
- `eslint-disable` comments without clear justification
- Adding new dependencies when existing packages already provide the functionality
- Missing Zod validation on API routes and form handling
- Formatting that disagrees with the repo's **configured** formatter — read the Biome/Prettier/ESLint config first, then flag deviations from it. Do not assume a house style: `rules/typescript.md` says follow the project's config, and the React Native profile below documents the opposite conventions for the same items, which proves they are per-project. Formatting the local `auto-format.sh` hook would fix on the next edit is not worth a finding
- Non-mobile-first CSS/Tailwind classes
- `console.log` statements left in code

---

## Step 2b: React Native Profile Overrides

Only apply this section when the **React Native profile** is active. It does not replace Categories 1-8 -- it re-points them at React Native semantics. Where a web-only rule does not apply (e.g. Next.js Server/Client boundary, `NEXT_PUBLIC_` env vars, `dynamic()` imports, Tailwind), silently skip it instead of flagging.

- **DRY (Category 1)**: cross-reference with the project's shared service, utility, design-system, and module directories. Flag re-implementations of the project's shared helpers -- logging, platform detection, responsive scaling, error capture, analytics, feature-flag hooks -- or any existing design-system component.
- **Security (Category 2)**: focus on RN-relevant items -- secrets in JS bundle (everything in the JS bundle is shippable to the device), unsafe storage of tokens or PII in `AsyncStorage` without encryption, deep-link handlers accepting unvalidated input, `WebView` with `originWhitelist: ['*']` / `javaScriptEnabled` for untrusted URLs, missing `react-native-permissions` checks before accessing camera/location/photos, hardcoded API keys for third-party SDKs (analytics, attribution, crash reporting, in-app purchases). Skip CSRF / `NEXT_PUBLIC_` / server-component leakage rules -- they do not apply.
- **TypeScript (Category 3)**: same strict rules. Additionally, project prefers `interface` over `type` (enforced by `@typescript-eslint/consistent-type-definitions`). Flag `type Foo = { ... }` aliases that could be interfaces.
- **React patterns (Category 4)**:
  - Hooks rules apply unchanged.
  - **Conditional rendering**: ALWAYS use ternary (`cond ? <X /> : null`) -- never `&&`. In React Native, falsy values like `0` from a numeric expression render as raw text and crash with "Text strings must be rendered within a <Text> component". This is a CRITICAL bug class, not a style nit.
  - **Components**: functional components with hooks. Custom hooks live in `hooks/` subdirectories adjacent to the feature.
  - **Imports**: absolute imports via the `app/*` alias (configured in `tsconfig.json` paths). Flag relative `../../` imports that climb out of a module.
  - Skip all Next.js Server/Client boundary rules (`"use client"`, server components, RSC props, etc.) -- they do not apply.
  - Skip `dynamic()` / `next/image` / `next/link` rules.
- **Clean code / SOLID (Category 5)**: unchanged.
- **Error handling (Category 6)**:
  - Project standard: ALWAYS use `async/await`. Flag `.then().catch()` chains as WARNING.
  - Use the project's error-reporting wrapper (e.g. a central `captureException`) for error reporting -- NOT the raw crash-reporter SDK call and NOT `console.error`.
  - Never use `console.*` directly -- use the project's logging service. See Category 9-RN.
- **Performance (Category 7)**:
  - Long lists must use `FlashList` from `@shopify/flash-list`, not `FlatList`/`ScrollView.map`, unless the list is provably small and bounded.
  - `useMemo`/`useCallback` for stable references passed into `FlashList`/`FlatList` `renderItem`, `keyExtractor`, animated style factories, and `react-native-reanimated` worklets.
  - Animations should use `react-native-reanimated` worklets -- flag layout-thread animations (`Animated` API with `useNativeDriver: false`) on style props that support native driver.
  - Use `expo-image` (already a dependency) rather than RN core `Image` for caching/perf, unless the file already uses core `Image` consistently.
  - Flag unbounded `useEffect` subscriptions/timers/listeners without cleanup -- mobile leaks compound across navigation.
- **Testing (Category 8)**: jest with `preset: "react-native"`. Tests live in `__tests__/` or co-located. Flag missing mocks for native modules (permissions, crash reporting, in-app purchases, push/analytics, etc.).

---

### Category 9-RN: Project-Specific Standards (React Native profile)

This replaces Category 9 when the React Native profile is active.

**What to flag:**

- **Logging service, never console**: raw `console.log/error/warn/info/debug` in application code is CRITICAL. Use the project's logging service (e.g. a `Logger.*` wrapper) instead. Enforce with the ESLint rule `no-console: "error"`.
- **Error reporting**: must go through the project's error-reporting wrapper (e.g. a central `captureException`). Do not call the raw crash-reporter SDK directly from feature code.
- **Translations -- CRITICAL**: only the source-locale file (e.g. `en-US.json`) may be edited by hand. When the project's other locales are managed by an external translation service, hand-editing them is CRITICAL -- they will be overwritten. Remove a translation key only from the source locale.
- **Conditional rendering with `&&`**: flag as CRITICAL (see Category 4 override) -- the project standard is `condition ? <X /> : null`.
- **`async/await` only**: `.then().catch()` chains are a WARNING.
- **Interfaces over types**: enforced via ESLint. Flag `type X = { ... }` object-shape aliases (unions/intersections of primitives are fine).
- **Absolute imports**: use the project's configured import alias (e.g. `app/*`, `@/*`). Flag `../../../` imports that escape the current module.
- **Store persistence conventions**: if the project marks persisted state fields with a naming convention, flag fields that break it in either direction (persisted without the marker, marked but not persisted).
- **Hook interface naming**: follow the project's convention (commonly the hook name with the first letter capitalized, options as `Use{Hook}Options`) — flag inconsistencies with neighboring hooks.
- **Generated code**: never edit codegen output by hand (GraphQL generated types, API clients) -- regenerate with the project's codegen script and import from the generated entry point.
- **Branding**: user-facing strings follow the project's brand spelling and capitalization rules.
- **`eslint-disable`** without clear justification.
- **Adding dependencies** when an existing one already covers it (e.g. another date library when `date-fns` is already in use; another animation lib when `react-native-reanimated` + `moti` exist).
- **Code style**: read the project's own Prettier config and review against it. A React Native project often differs from the web profile (indentation, quotes, print width) -- do not apply web style rules in this profile.
- **Commit messages** (only flag if reviewing the commit itself, not normal file findings): conventional-commits format, plus the project's own commit lint where it has one (subject length, whether a body is allowed).

---

### Category 10-RN: React Native Specific (React Native profile)

**What to flag:**

- **Platform checks**: use the project's platform helper (e.g. `PlatformHelper.isIOS()` / `isAndroid()`) instead of raw `Platform.OS === 'ios'`. Raw `Platform.OS` is INFO if it's a single isolated check; WARNING if it duplicates an existing helper.
- **Platform-specific files**: when divergence is large, prefer `Foo.ios.tsx` / `Foo.android.tsx` over sprawling `if (Platform.OS === ...)` branches.
- **Permissions**: any access to camera, microphone, location, photo library, contacts, notifications, or bluetooth must go through `react-native-permissions` with a `check` + `request` flow. Flag direct native module access that bypasses permission checks.
- **Safe areas**: screens that render at the top or bottom edge must use `useSafeAreaInsets` or `SafeAreaView` from `react-native-safe-area-context`. Hard-coded status-bar / notch padding is WARNING.
- **Responsive sizing**: pixel values for fonts, spacing, and component dimensions should use the project's scaling helpers (commonly built on `react-native-size-matters`). Raw pixel literals on small phones / tablets is WARNING.
- **Theming**: colors and spacing should come from the project's design tokens and theme hook (e.g. `useTheme()`). Hardcoded hex colors in components are WARNING.
- **Design system**: text must use the project's `<Text>` wrapper rather than RN core `<Text>` (the wrapper handles fonts, scaling, and a11y). Same for `Button`, `Page`, container components -- prefer the design-system version.
- **Navigation**: `@react-navigation/*` 6.x. Flag untyped `navigation.navigate('...')` calls -- screen params should use the typed param list. Flag deep links that do not validate the incoming params.
- **Lists**: prefer `FlashList` from `@shopify/flash-list`. `FlatList` is acceptable for short lists; `ScrollView` + `.map()` over potentially-large arrays is WARNING / CRITICAL depending on bound.
- **Images**: prefer `expo-image` over RN core `Image`. Always provide explicit `width`/`height` (or `contentFit` for `expo-image`) -- missing dimensions cause layout thrash.
- **Animations and gestures**: use `react-native-reanimated` (v3) and `react-native-gesture-handler`. Flag `Animated` API with `useNativeDriver: false` on a transform / opacity prop (it can use the native driver). Flag inline worklets that capture non-shared values without `runOnJS`.
- **Keyboard handling**: use `react-native-keyboard-controller` for keyboard-aware screens, not ad-hoc `KeyboardAvoidingView` + `Platform` branches when the project already wraps the screen.
- **State management**: Redux is legacy for global state, Zustand for newer local/feature state, Apollo cache for server state. Adding new Redux slices is WARNING -- prefer Zustand unless extending an existing slice. Persisting Zustand requires the project's persist-marker (see Category 9-RN).
- **Feature flags**: use the project's feature-flag hooks (boolean / payload / experiment variants) rather than inline gating. Inline `if (__DEV__)` checks for gating new features is WARNING.
- **Environment / config**: use the project's typed env accessor (commonly wrapping `react-native-config`) instead of direct `process.env.*` access in app code.
- **Native module side effects at import time**: native modules (crash reporting, analytics/attribution, in-app purchases, BLE, WebRTC, etc.) doing side-effectful work at top-level import in feature files. They should be initialized in `App.tsx` or a provider, and feature code should call into a thin service wrapper.
- **WebView**: `originWhitelist`, `javaScriptEnabled`, `injectedJavaScript`, and `source.uri` validation -- any WebView with `originWhitelist: ['*']` plus user-controlled URL is CRITICAL.
- **Memory leaks**: `useEffect` subscriptions to `EventEmitter`, `AppState`, `Linking`, `NetInfo`, BLE listeners, timers (`setInterval`/`setTimeout`), and gesture handlers must return a cleanup function. Missing cleanup is WARNING (CRITICAL on a screen used in a stack that can mount many times).
- **Reanimated worklets**: capturing JS scope values inside a worklet, calling JS functions without `runOnJS`, and mutating non-`SharedValue` from a worklet are all bugs.
- **Apollo Client**: prefer the project's generated GraphQL hooks over hand-written ones. Flag `useQuery(MY_DOC)` without the generated wrapper, missing `fetchPolicy` on queries that need fresh data, and missing optimistic updates on mutations affecting the visible list.
- **Logging PII**: do not log user emails, tokens, payment data, or location through the logging service (it forwards to console in dev, but the habit leaks into crash-reporter breadcrumbs in some configs).
- **In-app purchases**: the project's IAP SDK (e.g. RevenueCat) is the single source of truth -- flag direct StoreKit / Play Billing calls. Use the project's subscription/paywall hooks rather than calling the SDK directly.

---

## Step 3: Output Format

Present the review in the following structured format:

### Review Header

Start with a one-line summary of scope, naming the profile that was used:

```
Reviewing (Web profile): 3 files, 142 lines changed on branch user-profile
Reviewing (React Native profile): 3 files, 142 lines changed on branch settings-crash-fix
```

### Findings

Group findings by file. Within each file, order by severity (CRITICAL first, then WARNING, then INFO).

For each finding, use this exact format:

```
**[SEVERITY] Category: Brief Title**
- **File**: `path/to/file.ts:lineNumber`
- **Issue**: Clear description of the problem
- **Why it matters**: Brief explanation of the impact
- **Suggested fix**: Concrete code suggestion or approach
```

If a file has no findings, do not include it in the output.

In diff modes (uncommitted, staged, `--pr`), a real defect in lines the diff did not introduce gets **PRE-EXISTING** after its severity (`**[WARNING · PRE-EXISTING] ...**`). It does not count toward the verdict.

### Summary Table

End with a summary:

```
| Severity | Count |
|----------|-------|
| CRITICAL | N     |
| WARNING  | N     |
| INFO     | N     |
```

Add a row for PRE-EXISTING when any exist. With no findings, skip the table and say plainly: "No issues found."

### Overall Verdict

Provide one of these verdicts:

- **BLOCK** -- Critical issues found that must be resolved before merging
- **APPROVE WITH COMMENTS** -- No critical issues, but warnings should be addressed
- **APPROVE** -- Code looks good, only minor suggestions

Include a brief paragraph explaining the overall code quality and the most important areas to address.

## Review Principles

Follow these principles to ensure high-quality, useful reviews:

1. **No false positives** -- Only flag issues you are confident about. When uncertain, phrase as a question rather than a finding. Before reporting a CRITICAL or WARNING, re-read the cited lines and follow the code path to its end (the guard is often in the caller); run it where that is cheap. Never guess a filename or line number.
2. **Read full context** -- Read the complete file for every changed file, not just the diff hunks. A change may look wrong in isolation but be correct in context, and DRY violations, security flows and architectural concerns are invisible inside a hunk.
3. **Be specific and actionable** -- Every finding must include a concrete suggestion for how to fix it. Vague comments like "this could be improved" are not acceptable.
4. **Respect intentional decisions** -- If code has a comment explaining why it is written a certain way, do not flag it unless the comment itself is wrong.
5. **Prioritize impact** -- Focus on issues that affect correctness, security, and maintainability. Style issues are lowest priority.
6. **Check existing patterns** -- Before flagging something as non-standard, search the codebase for how similar code is written elsewhere. The existing pattern might be intentional.
7. **One review, not a rewrite** -- The goal is to catch problems, not to suggest a complete rewrite of working code.
8. **Name the class** -- When a defect can repeat, grep the scope for the same pattern and list every location in one finding, so the author fixes all of them in one round.
9. **Scale with diff size** -- For small changes, be thorough on every line. For large changes (>1000 lines), focus on CRITICAL and WARNING findings and note that INFO-level items would require a narrower scope.

## Important Notes

- This command is **read-only**. Do not modify any files, create commits, or push changes.
- When reviewing PR diffs (`--pr` mode), consider the cumulative effect of all commits, not just individual changes.
- **Web profile**: cross-reference with `packages/shared` and `packages/ui` when checking for DRY violations.
- **React Native profile**: cross-reference with the project's shared service, utility, and design-system directories when checking for DRY violations. Treat generated GraphQL output and `node_modules/` as read-only.
- For GraphQL-related code, check that generated types from `graphql-codegen` are being used correctly -- import from the project's generated types entry point rather than hand-writing them.
- When reviewing Zustand stores, verify that state updates are immutable and selectors are properly memoized. In the React Native profile, also verify the project's persist-marker convention on persisted fields.
- If no issues are found for a category, skip it entirely in the output. Do not list categories with zero findings.
