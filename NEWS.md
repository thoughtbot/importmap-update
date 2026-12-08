# News

## Unreleased

### Added

- Named `groups` in the config. Packages matching a group's patterns are
  updated together in one PR regardless of bump kind.

### Changed

### Removed

### Deprecated

### Fixed

- Use Octokit's `add_label` instead of the nonexistent `create_label` when
  creating missing labels, which raised `NoMethodError` with Octokit v10.

### Security
