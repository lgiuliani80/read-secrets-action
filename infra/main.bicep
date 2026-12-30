targetScope = 'subscription'

@description('Azure region for the resource group and resources.')
param location string = 'italynorth'

@description('Name of the resource group to create.')
param resourceGroupName string

param appname string = 'testapimkv'
param env string = 'dev'
param locShort string = 'itn'
param instanceId string = '01'

@description('Email address of the API Management publisher.')
@minLength(1)
param publisherEmail string

resource resourceGroup 'Microsoft.Resources/resourceGroups@2024-03-01' = {
  name: resourceGroupName
  location: location
  tags: {
    SecurityControl: 'Ignore'
  }
}

module resources './resources.bicep' = {
  name: 'apim-keyvault'
  scope: resourceGroup
  params: {
    location: location
    appname: appname
    env: env
    locShort: locShort
    instanceId: instanceId
    publisherEmail: publisherEmail
  }
}

output keyVaultUri string = resources.outputs.keyVaultUri
output apiManagementName string = resources.outputs.apiManagementName
