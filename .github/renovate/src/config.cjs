// We never want Renovate to create any PRs or issues under any circumstances
// Updates must only add commits on top of master, with no PR fallback on failure
// The pinned source patch blocks both platform creation APIs and keeps staging
// branches local; retain those guards when upgrading Renovate
// The no-PR result must retain Renovate's typed outcome, including blocked updates
module.exports = {
  // Identify the platform before the first authenticated GitHub request
  endpoint: "https://api.github.com/",
  internalHostAccess: "block",
  // Attribute commits to the Actions bot independently of the push token owner
  gitAuthor:
    "github-actions[bot] <41898282+github-actions[bot]@users.noreply.github.com>",
  allowedCommands: [
    "^bun install --ignore-scripts --no-save --production$",
    "^bun tools/renovate/artifacts\\.ts$",
  ],
  // Post-upgrade tasks filter inherited env; forward only the read-only token
  customEnvVariables: process.env.GH_TOKEN ? { GH_TOKEN: process.env.GH_TOKEN } : {},
  onboarding: false,
  requireConfig: "required",
  force: {
    baseBranchPatterns: ["master"],
    branchPrefix: "renovate/",
    automerge: true,
    automergeType: "branch",
    platformCommit: "disabled",
    platformAutomerge: false,
    ignoreTests: true,
    // Staging commits stay local; artifact errors still block master updates
    statusCheckWhen: {
      artifactError: "never",
      minimumReleaseAge: "never",
      mergeConfidence: "never",
    },
    dependencyDashboard: { enabled: false },
    dependencyDashboardApproval: false,
    configWarningReuseIssue: false,
    configMigration: false,
    vulnerabilityAlerts: { enabled: false },
    // Match human scope: summary subjects without semantic type(scope) prefixes
    semanticCommits: "disabled",
    commitMessagePrefix: "deps:",
  },
};
