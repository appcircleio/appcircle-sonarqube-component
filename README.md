# Appcircle SonarQube Component

This step installs [SonarQube CLI](https://www.sonarqube.org/) and runs `sonar-scanner` with given options.

**Optional Input Variables**
- `$AC_SONAR_VERSION`: SonarQube CLI version. If no version is given latest will be used.
- `$AC_SONAR_PARAMETERS`: Scanner parameters written in Java properties format. If your project has `sonar-project.properties` file it will append those properties to your file. Leave empty if you want to use your own file.
- `$AC_SONAR_EXTRA_PARAMETERS`: Extra command line parameters for `sonar-scanner` command. Enter **-X** for debug mode.

## Running tests

Requires [RSpec](https://rspec.info) gem and Ruby standard library (Coverage). No Gemfile or Bundler needed.

```bash
ruby test/test_main.rb
```

Tests use fake `curl`, `unzip` and `sonar-scanner` executables inside a temp directory, so no network access or real SonarQube CLI is needed. A coverage report is printed at the end of each run.
