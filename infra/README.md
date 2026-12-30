# APIM and private Key Vault

Deploy `main.bicep` at subscription scope, supplying a resource group name and
an API Management publisher email:

```powershell
az deployment sub create --location italynorth --template-file .\infra\main.bicep --parameters resourceGroupName='your-resource-group' publisherEmail='admin@example.com'
```

Replace the example values before deploying. The deployment identity needs
permission to create the resource group, resources and role assignment.
Key Vault and API Management names must be globally unique; the generated Key
Vault name must not exceed 24 characters.

The template uses Standard v2 because Basic v2 does not support outbound VNet
integration. Standard v2 leaves the APIM gateway publicly accessible. The Key
Vault disables public access and trusted-service bypass; its private DNS zone
is linked to the VNet.

Outbound VNet integration applies to the APIM gateway. It does not by itself
guarantee that APIM control-plane features, such as Key Vault-backed named
values, can reach a private-only vault. Microsoft documents additional
[Key Vault firewall requirements](https://learn.microsoft.com/en-us/azure/api-management/api-management-howto-properties#requirements-for-key-vault-firewall)
for those features.
