# Read Secrets Action

A composite GitHub Action that reads Azure Key Vault secrets **without storing any Azure credential in GitHub**.

The action requests a GitHub OIDC token and presents it to a Key Vault "secrets" facade published on Azure API Management (APIM). APIM validates the token and calls Key Vault with its managed identity, so the vault can stay completely private. This repository also contains everything needed to deploy that backend.

- [GitHub.com and GHE.com](#githubcom-and-ghecom)
- [Using the action](#using-the-action)
- [Deploy on Azure](#deploy-on-azure)
  - [Infrastructure (Bicep)](#1-infrastructure-bicep)
  - [API configuration (APIOps)](#2-api-configuration-apiops)
- [Verify the deployment](#verify-the-deployment)

## GitHub.com and GHE.com

Both GitHub.com and GitHub Enterprise Cloud with data residency (GHE.com) are supported. They use different OIDC issuers:

| Platform | OIDC issuer (`<issuer-url>`) |
|---|---|
| GitHub.com | `https://token.actions.githubusercontent.com` |
| GHE.com | `https://token.actions.<subdomain>.ghe.com` |

`<subdomain>` is your enterprise subdomain, as in `https://<subdomain>.ghe.com`. Use the matching issuer wherever this document refers to `<issuer-url>`.

On GHE.com, sign in with the GitHub CLI and select your host before running the `gh` commands below:

```powershell
gh auth login --hostname <subdomain>.ghe.com
$env:GH_HOST = "<subdomain>.ghe.com"
```

## Using the action

```yaml
# MANDATORY SECTION!
# The following permissions are required for the action to function correctly.
permissions:
  contents: read
  id-token: write

jobs:
  build:
    runs-on: ubuntu-latest
    steps:
      - name: Read secrets
        id: vault
        uses: <your-org-name>/read-secrets-action@<tag-name> # Replace <your-org-name> and <tag-name> with your organization and the tag of the action you want to use
        with:
          url: ${{ vars.SECRETS_URL }} # https://<apim-name>.azure-api.net/secrets
          secrets: db-password, api-key # just omit to retrieve all secrets. Regex is supported with `is-regex: true`

      - name: Use a secret
        shell: bash
        env:
          DB_PASSWORD: ${{ fromJSON(steps.vault.outputs.secrets)['db-password'] }}
        run: ./deploy.sh
```

> `url` must point to the APIM facade, not to `*.vault.azure.net`: Key Vault does not accept GitHub tokens.

### Inputs

| Name | Required | Default | Description |
|---|---|---|---|
| `url` | yes | | URL of the Key Vault `secrets` path exposed by APIM. |
| `secrets` | no | `*` | Comma-separated secret names, or `*` for all. With `is-regex: true`, a regular expression matched against the secret names. |
| `is-regex` | no | `false` | Treat `secrets` as a regular expression. |
| `debug-mode` | no | `false` | Log the token issuer, audience and subject, plus the secret listing. Secret values and the token are not logged. |

```yaml
# All secrets
with:
  url: ${{ vars.SECRETS_URL }}

# Every secret whose name starts with "prod-"
with:
  url: ${{ vars.SECRETS_URL }}
  secrets: "^prod-"
  is-regex: true
```

### Output

`secrets` is a JSON object mapping each secret name to its value:

```yaml
${{ fromJSON(steps.vault.outputs.secrets)['secret-name'] }}
```

### Behavior

- The **latest version** of each secret is returned.
- Every value is registered as a log mask.
- Failed HTTP calls are retried up to 3 times, after 1, 2 and 4 seconds.
- The runner needs PowerShell 7 (`pwsh`), which is cross-platform. All Github-hosted runners include it by default.
- If this repository is private, [allow access to the action](https://docs.github.com/en/actions/sharing-automations/sharing-actions-and-workflows-from-your-private-repository) from the consuming repositories.

## Deploy on Azure

```mermaid
flowchart LR
    runner["GitHub Actions runner<br/>read-secrets-action"]
    issuer["GitHub OIDC issuer<br/>GitHub.com: token.actions.githubusercontent.com<br/>GHE.com: token.actions.SUBDOMAIN.ghe.com"]

    subgraph azure["Azure resource group"]
        apim["API Management - Standard v2<br/>apim-*<br/>public gateway, system-assigned identity"]

        subgraph vnet["VNet vnet-* (10.0.0.0/16)"]
            subgraph apimsub["Subnet apim (10.0.1.0/24) + NSG nsg-*"]
                integration["APIM outbound<br/>VNet integration"]
            end
            subgraph pesub["Subnet pe (10.0.0.0/24)"]
                pe["Private endpoint pep-*<br/>NIC nic-vault-*"]
            end
        end

        dns["Private DNS zone<br/>privatelink.vaultcore.azure.net"]
        kv["Key Vault kv-*<br/>public network access disabled"]
        log["Log Analytics workspace<br/>log-*"]
    end

    apim -. "diagnostic settings: all logs" .-> log
    runner -- "1. request OIDC token" --> issuer
    runner -- "2. HTTPS + OIDC token" --> apim
    apim -. "3. fetch signing keys" .-> issuer
    apim -- "4. request with managed identity token" --> integration
    integration -- "5. private traffic" --> pe
    pe -- "Private Link" --> kv
    dns -. "linked to VNet, resolves the vault to the private IP" .- vnet
    apim -. "RBAC: Key Vault Secrets User" .-> kv
```

### 1. Infrastructure (Bicep)

[`infra/main.bicep`](infra/main.bicep) is a subscription-scope deployment that creates the resource group and the resources shown above. Resources are named `<type>-<appname>-<env>-<locShort><instanceId>`.

All APIM logs are sent to the Log Analytics workspace (30-day retention), in resource-specific tables such as `ApiManagementGatewayLogs`. Here under `TraceRecords` you can find the data traced using the `<trace>` policy, like the `sub` of the incoming JWT token, to correlate accesses with specific workflows running on specific branches / environments of specific repositories, thus giving full traceability across the system.

| Parameter | Default | Description |
|---|---|---|
| `resourceGroupName` | *(required)* | Resource group to create. |
| `publisherEmail` | *(required)* | APIM publisher email. |
| `location` | `italynorth` | Azure region. |
| `appname` | `testapimkv` | Application name. |
| `env` | `dev` | Environment name. |
| `locShort` | `itn` | Short region code. |
| `instanceId` | `01` | Instance number. |

```powershell
az login
az account set --subscription "<subscription-id>"
az deployment sub create `
  --location italynorth `
  --template-file .\infra\main.bicep `
  --parameters resourceGroupName='<resource-group>' publisherEmail='<email>' appname='<appname>'
```

Notes:

- You need permission to create resource groups, resources and role assignments.
- API Management v2 instances do require `Microsoft.Web` provider registration in the subscription.
- Key Vault and APIM names must be globally unique, so choose your own `appname`. The Key Vault name is limited to 24 characters.

#### Add a test secret

The vault has no public access, but secrets can still be created through the Azure management plane (for example with the Contributor role):

```powershell
'{"properties":{"value":"hello-world"}}' | Set-Content secret.json
az rest --method put `
  --url "https://management.azure.com/subscriptions/<subscription-id>/resourceGroups/<resource-group>/providers/Microsoft.KeyVault/vaults/<key-vault-name>/secrets/demo-secret?api-version=2023-07-01" `
  --body "@secret.json"
Remove-Item secret.json
```

### 2. API configuration (APIOps)

The APIM configuration (the `keyvaultaccess` API, its policy and the `GitHubIssuer` named value) is stored in [`apiops/`](apiops) and managed with the [APIOps CLI](https://github.com/Azure/apiops-cli).

> **IMPORTANT**: the [API policy](apiops/apis/keyvaultaccess/policy.xml) validates the token issuer and audience only, and the `required-claims` block is commented out. As shipped, on GitHub.com a workflow in **any GitHub repository** that knows the URL can read the secrets. Uncomment the block and restrict it to your organization, repository or branch (claims such as `repository_owner`, `repository` or `ref`).  
>
> *Data Residency enterprises have an Enterprise-dedicated Issuer URL, so even if the `required-claims` block is commented out, only workflows belonging to the enterprise can read the secrets. Any repository in the enterprise still can, so restrict the claims if that is too broad.*

#### Prerequisites

The workflows sign in to Azure with OIDC, using a user-assigned managed identity or an Entra app registration:

1. Add a federated credential for this repository's default branch:
   - Issuer: `<issuer-url>` (see [GitHub.com and GHE.com](#githubcom-and-ghecom))
   - Audience: `api://AzureADTokenExchange`
   - Subject: `repo:<owner>@<owner-id>/<repo>@<repo-id>:ref:refs/heads/master`

   The subject includes the numeric IDs of the owner and the repository. Retrieve them with:

   ```powershell
   gh api repos/<owner>/<repo> --jq '.owner.id' # <owner-id>
   gh api repos/<owner>/<repo> --jq '.id'       # <repo-id>
   ```
2. Grant the identity **API Management Service Contributor** on the source and target APIM instances.
3. For the import workflow, enable **Settings → Actions → General → Allow GitHub Actions to create and approve pull requests**.

Set the variables under **Settings → Secrets and variables → Actions → Variables**, or with `gh variable set <NAME> --body "<value>"`.

#### APIOps Import (optional)

[`apiops-import.yml`](.github/workflows/apiops-import.yml) extracts the configuration of an existing APIM instance and opens a pull request with the changes. **You do not need it to run this workflow as the right APIM configuration is already in this repository**.

| Variable | Description |
|---|---|
| `AZURE_CLIENT_ID` | Client ID of the deployment identity. |
| `AZURE_TENANT_ID` | Entra tenant ID. |
| `AZURE_SUBSCRIPTION_ID` | Subscription containing APIM. |
| `APIM_SOURCE_RESOURCE_GROUP` | Resource group of the source APIM. |
| `APIM_SOURCE_SERVICE_NAME` | Name of the source APIM. |

#### APIOps Publish

[`apiops-publish.yml`](.github/workflows/apiops-publish.yml) runs a dry run and then publishes `apiops/` to the target APIM.

| Variable | Required | Description |
|---|---|---|
| `AZURE_CLIENT_ID` | yes | Client ID of the deployment identity. |
| `AZURE_TENANT_ID` | yes | Entra tenant ID. |
| `AZURE_SUBSCRIPTION_ID` | yes | Subscription containing APIM. |
| `APIM_TARGET_RESOURCE_GROUP` | yes | Resource group of the target APIM. |
| `APIM_TARGET_SERVICE_NAME` | yes | Name of the target APIM, e.g. `apim-<appname>-dev-itn01`. |
| `APIOPS_NAMEDVALUE__GITHUB_ISSUER` | yes | `<issuer-url>` without trailing slash: `https://token.actions.githubusercontent.com` (GitHub.com) or `https://token.actions.<subdomain>.ghe.com` (GHE.com). It's the value for `GitHubIssuer` named value. |
| `APIOPS_SERVICEURL__KEYVAULTACCESS` | yes | `https://<key-vault-name>.vault.azure.net/secrets/`. It's the value for the API backend URL. |
| `APIOPS_ARTIFACT_PATH` | no | Artifact folder. Default `apiops`. |
| `APIOPS_VERSION` | no | APIOps CLI version. Default `1.0.5`. |
| `APIOPS_NODE_VERSION` | no | Node.js version. Default `22`. |

Run it from the **Actions** tab or with:

```powershell
gh workflow run apiops-publish.yml --ref master
```

## Verify the deployment

[`read-secrets-example.yml`](.github/workflows/read-secrets-example.yml) runs the action from this repository against your deployment.

First set this variable:

| Variable | Value |
|---|---|
| `SECRETS_URL` | `https://<apim-name>.azure-api.net/secrets` |

```powershell
gh variable set SECRETS_URL --body "https://<apim-name>.azure-api.net/secrets"
gh workflow run read-secrets-example.yml --ref master -f secret_name=demo-secret
gh run watch
```

| Workflow input | Default | Description |
|---|---|---|
| `secrets` | `*` | Secrets to retrieve. |
| `secret_name` | | Optional name of one secret to use in a dedicated step. It must be among the retrieved ones. |

A successful run reports the number of retrieved secrets and, if `secret_name` is set, the length of its value. The workflow needs no Azure sign-in: the OIDC token is the only credential.

If it fails:

- **401**: check that the `GitHubIssuer` named value matches the issuer of your platform (the workflow log shows it on the `Issuer` line, since `debug-mode` is on), and check any `required-claims` in the policy.
- **403**: check the APIM identity's role on the vault (new role assignments can take a few minutes), the private endpoint and DNS, and that the requested secrets are enabled.
- **404**: check that the APIOps publish succeeded, `SECRETS_URL` is correct and the secret exists.
