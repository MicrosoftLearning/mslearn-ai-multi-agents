param environmentName string
param location string
param suffix string
param bootstrapImage string
param mcpEntraClientId string
param mcpEntraTenantId string

var appName = 'mcp-${take(environmentName, 16)}-${take(suffix, 6)}'

resource registry 'Microsoft.ContainerRegistry/registries@2023-07-01' = {
  name: 'acrmcp${suffix}'
  location: location
  sku: {
    name: 'Basic'
  }
  properties: {
    adminUserEnabled: false
  }
}

resource pullIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' = {
  name: 'id-${appName}-pull'
  location: location
}

var acrPullRoleId = subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '7f951dda-4ed3-4680-a7ca-43fe172d538d')

resource registryPullRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(registry.id, pullIdentity.id, acrPullRoleId)
  scope: registry
  properties: {
    roleDefinitionId: acrPullRoleId
    principalId: pullIdentity.properties.principalId
    principalType: 'ServicePrincipal'
  }
}

resource workspace 'Microsoft.OperationalInsights/workspaces@2023-09-01' = {
  name: 'log-${take(environmentName, 18)}-${take(suffix, 6)}'
  location: location
  properties: {
    sku: {
      name: 'PerGB2018'
    }
    retentionInDays: 30
    features: {
      enableLogAccessUsingOnlyResourcePermissions: true
    }
  }
}

resource containerEnvironment 'Microsoft.App/managedEnvironments@2024-03-01' = {
  name: 'cae-${take(environmentName, 18)}-${take(suffix, 6)}'
  location: location
  properties: {
    appLogsConfiguration: {
      destination: 'log-analytics'
      logAnalyticsConfiguration: {
        customerId: workspace.properties.customerId
        sharedKey: workspace.listKeys().primarySharedKey
      }
    }
  }
}

resource containerApp 'Microsoft.App/containerApps@2024-03-01' = {
  name: appName
  location: location
  tags: {
    'azd-service-name': 'mcp'
  }
  identity: {
    type: 'SystemAssigned, UserAssigned'
    userAssignedIdentities: {
      '${pullIdentity.id}': {}
    }
  }
  dependsOn: [
    registryPullRole
  ]
  properties: {
    managedEnvironmentId: containerEnvironment.id
    configuration: {
      activeRevisionsMode: 'Single'
      registries: [
        {
          server: registry.properties.loginServer
          identity: pullIdentity.id
        }
      ]
      ingress: {
        external: true
        targetPort: 80
        transport: 'auto'
        allowInsecure: false
      }
    }
    template: {
      containers: [
        {
          name: 'mcp'
          image: bootstrapImage
          env: [
            {
              name: 'PORT'
              value: '8000'
            }
          ]
          resources: {
            cpu: json('0.5')
            memory: '1Gi'
          }
        }
      ]
      scale: {
        minReplicas: 0
        maxReplicas: 2
      }
    }
  }
}

resource authConfig 'Microsoft.App/containerApps/authConfigs@2024-03-01' = {
  parent: containerApp
  name: 'current'
  properties: {
    platform: {
      enabled: true
    }
    globalValidation: {
      unauthenticatedClientAction: 'Return401'
    }
    identityProviders: {
      azureActiveDirectory: {
        enabled: true
        registration: {
          clientId: mcpEntraClientId
          openIdIssuer: '${environment().authentication.loginEndpoint}${mcpEntraTenantId}/v2.0'
        }
        validation: {
          allowedAudiences: [
            'api://${mcpEntraClientId}'
            mcpEntraClientId
          ]
          defaultAuthorizationPolicy: {
            allowedApplications: [
              '04b07795-8ddb-461a-bbee-02f9e1bf7b46'
            ]
          }
        }
      }
    }
  }
}

output containerAppName string = containerApp.name
output containerRegistryName string = registry.name
output containerRegistryEndpoint string = registry.properties.loginServer
output mcpServerUrl string = 'https://${containerApp.properties.configuration.ingress.fqdn}/mcp'
output mcpTokenScope string = 'api://${mcpEntraClientId}/.default'
output managedIdentityPrincipalId string = containerApp.identity.principalId
