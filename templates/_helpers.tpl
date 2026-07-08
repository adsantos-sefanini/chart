{{/*
Common name helpers
*/}}
{{- define "saiapp.configMapName" -}}
{{ .Values.global.appName }}-config
{{- end }}

{{- define "saiapp.secretName" -}}
{{ .Values.global.appName }}-secret
{{- end }}

{{- define "saiapp.secretProviderClassName" -}}
{{ .Values.global.appName }}-spc
{{- end }}

{{/*
Queue/job resource name prefix. When queuePrefix is set, produces "prefix-name".
When empty, produces just "name" (no leading dash).
*/}}
{{- define "saiapp.queueResourceName" -}}
{{- if .prefix }}{{ .prefix }}-{{ .name }}{{- else }}{{ .name }}{{- end -}}
{{- end }}

{{/*
Resolve the effective secret provider type.
If secretProvider.type is set, use it. Otherwise, derive from cloudProvider.
*/}}
{{- define "saiapp.secretProviderType" -}}
{{- if .Values.global.secretProvider.type -}}
  {{- .Values.global.secretProvider.type -}}
{{- else if eq .Values.global.cloudProvider "AWS" -}}
  aws-secrets-manager
{{- else if eq .Values.global.cloudProvider "Azure" -}}
  azure-keyvault
{{- else if eq .Values.global.cloudProvider "GCP" -}}
  gcp
{{- end -}}
{{- end }}

{{/*
Returns "true" when the resolved secret provider uses CSI Secrets Store (not plain kubernetes).
*/}}
{{- define "saiapp.useSecretsStoreCsi" -}}
{{- $type := include "saiapp.secretProviderType" . -}}
{{- if or (eq $type "aws-secrets-manager") (eq $type "azure-keyvault") (eq $type "gcp") -}}true{{- end -}}
{{- end }}

{{/*
envFrom block — configmap + secret refs used by all pods.
GCP: secretRef is omitted because GKE's managed CSI driver does not support secretObjects.
Secrets are instead injected as env vars via the gcpSecretsWrapper.
*/}}
{{- define "saiapp.envFrom" -}}
- configMapRef:
    name: {{ include "saiapp.configMapName" . }}
{{- if not .Values.global.gcp.enabled }}
- secretRef:
    name: {{ include "saiapp.secretName" . }}
{{- end }}
{{- end }}

{{/*
GCP secrets wrapper — reads secret files mounted by CSI and exports them as env vars
before executing the original entrypoint. No-op on AWS/Azure.
Expects a dict with keys: root (top-level context $), entrypoint (e.g. "dotnet main.dll").
*/}}
{{- define "saiapp.gcpSecretsWrapper" -}}
{{- if .root.Values.global.gcp.enabled }}
command: ["/bin/sh", "-c"]
args:
  - |
    for f in /mnt/secrets-store/*; do
      [ -f "$f" ] && export "$(basename "$f")"="$(cat "$f")"
    done
    exec {{ .entrypoint }}
{{- end }}
{{- end }}

{{/*
imagePullSecrets block. Only rendered when pullSecret is set.
*/}}
{{- define "saiapp.imagePullSecrets" -}}
{{- if .Values.global.image.pullSecret }}
- name: {{ .Values.global.image.pullSecret }}
{{- end }}
{{- end }}

{{/*
CSI secrets-store volume. Rendered only when using a CSI-backed secret provider.
*/}}
{{- define "saiapp.secretsStoreVolume" -}}
{{- if include "saiapp.useSecretsStoreCsi" . }}
- name: secrets-store
  csi:
    driver: {{ if eq .Values.global.cloudProvider "GCP" }}secrets-store-gke.csi.k8s.io{{ else }}secrets-store.csi.k8s.io{{ end }}
    readOnly: true
    volumeAttributes:
      secretProviderClass: {{ include "saiapp.secretProviderClassName" . }}
{{- end }}
{{- end }}

{{/*
CSI secrets-store volume mount. Rendered only when using a CSI-backed secret provider.
*/}}
{{- define "saiapp.secretsStoreVolumeMount" -}}
{{- if include "saiapp.useSecretsStoreCsi" . }}
- name: secrets-store
  mountPath: /mnt/secrets-store
  readOnly: true
{{- end }}
{{- end }}

{{/*
Pod labels driven by cloudProvider.
Azure: adds workload identity label. AWS: empty.
*/}}
{{- define "saiapp.podLabels" -}}
{{- if .Values.global.azure.enabled }}
azure.workload.identity/use: "true"
{{- end }}
{{- end }}

{{/*
Node selector driven by cloudProvider.
Azure: uses azure.nodeSelector. AWS: empty.
*/}}
{{- define "saiapp.nodeSelector" -}}
{{- if and .Values.global.azure.enabled .Values.global.azure.nodeSelector }}
nodeSelector:
  {{- toYaml .Values.global.azure.nodeSelector | nindent 2 }}
{{- end }}
{{- end }}

{{/*
Ingress annotations driven by cloudProvider.
AWS: ALB annotations. Azure: NGINX annotations.
*/}}
{{- define "saiapp.ingressAnnotations" -}}
{{- if .Values.global.aws.enabled }}
alb.ingress.kubernetes.io/certificate-arn: {{ .Values.global.aws.acmCertArn }}
alb.ingress.kubernetes.io/group.name: {{ .Values.global.ingress.groupName }}
alb.ingress.kubernetes.io/healthcheck-path: {{ .Values.global.ingress.healthcheckPath }}
alb.ingress.kubernetes.io/listen-ports: '[{"HTTPS":443}]'
alb.ingress.kubernetes.io/scheme: internet-facing
alb.ingress.kubernetes.io/ssl-redirect: "443"
alb.ingress.kubernetes.io/target-type: ip
{{- else if .Values.global.azure.enabled }}
kubernetes.io/ingress.class: nginx
nginx.ingress.kubernetes.io/upstream-hash-by: $remote_addr consistent
nginx.ingress.kubernetes.io/proxy-request-buffering: "off"
nginx.ingress.kubernetes.io/proxy-buffer-size: "128k"
nginx.ingress.kubernetes.io/proxy-buffers-number: "8"
nginx.ingress.kubernetes.io/proxy-busy-buffers-size: "256k"
{{- else if .Values.global.gcp.enabled }}
kubernetes.io/ingress.class: gce
networking.gke.io/managed-certificates: {{ .Values.global.appName }}-cert
{{- end }}
{{- end }}

{{/*
Ingress class name driven by cloudProvider.
*/}}
{{- define "saiapp.ingressClassName" -}}
{{- if .Values.global.aws.enabled -}}
alb
{{- else if .Values.global.azure.enabled -}}
nginx
{{- else if .Values.global.gcp.enabled -}}
gce
{{- end -}}
{{- end }}

{{/*
Build the list of secret entries as [{env, name}] pairs.
  env  = the environment variable name the app expects (hardcoded)
  name = the secret name in the external store (from values.yaml *SecretName fields)
Only entries whose *SecretName is non-empty are included.
*/}}
{{- define "saiapp.secretEntries" -}}
{{- $e := list -}}
{{- with .Values.global -}}
  {{/* ── AI API keys ── */}}
  {{- if .ai.anthropicApiKeySecretName }}{{ $e = append $e (dict "env" "ANTHROPIC_API_KEY" "name" .ai.anthropicApiKeySecretName) }}{{ end -}}
  {{- if .ai.cursorApiKeySecretName }}{{ $e = append $e (dict "env" "CURSOR_API_KEY" "name" .ai.cursorApiKeySecretName) }}{{ end -}}
  {{- if .ai.geminiApiKeySecretName }}{{ $e = append $e (dict "env" "GEMINI_API_KEY" "name" .ai.geminiApiKeySecretName) }}{{ end -}}
  {{- if .ai.openaiApiKeySecretName }}{{ $e = append $e (dict "env" "OPENAI_API_KEY" "name" .ai.openaiApiKeySecretName) }}{{ end -}}
  {{/* ── MongoDB ── */}}
  {{- if .mongoDb.connectionStringSecretName }}{{ $e = append $e (dict "env" "MongoDbConnectionString" "name" .mongoDb.connectionStringSecretName) }}{{ end -}}
  {{/* ── Encryption ── */}}
  {{- if .encryption.tokenEncryptionKeySecretName }}{{ $e = append $e (dict "env" "TokenEncryptionKey" "name" .encryption.tokenEncryptionKeySecretName) }}{{ end -}}
  {{/* ── GitHub ── */}}
  {{- if .auth.github.appPrivateKeySecretName }}{{ $e = append $e (dict "env" "GitHubApp__PrivateKey" "name" .auth.github.appPrivateKeySecretName) }}{{ end -}}
  {{- if .auth.github.automationTokenSecretName }}{{ $e = append $e (dict "env" "GH_AUTOMATION_TOKEN" "name" .auth.github.automationTokenSecretName) }}{{ end -}}
  {{- if .auth.github.clientIdSecretName }}{{ $e = append $e (dict "env" "GitHubClientId" "name" .auth.github.clientIdSecretName) }}{{ end -}}
  {{- if .auth.github.clientSecretSecretName }}{{ $e = append $e (dict "env" "GitHubClientSecret" "name" .auth.github.clientSecretSecretName) }}{{ end -}}
  {{/* ── Jira ── */}}
  {{- if .auth.jira.clientIdSecretName }}{{ $e = append $e (dict "env" "JiraClientId" "name" .auth.jira.clientIdSecretName) }}{{ end -}}
  {{- if .auth.jira.clientSecretSecretName }}{{ $e = append $e (dict "env" "JiraClientSecret" "name" .auth.jira.clientSecretSecretName) }}{{ end -}}
  {{/* ── GitLab ── */}}
  {{- if .auth.gitLab.clientIdSecretName }}{{ $e = append $e (dict "env" "GitLabClientId" "name" .auth.gitLab.clientIdSecretName) }}{{ end -}}
  {{- if .auth.gitLab.clientSecretSecretName }}{{ $e = append $e (dict "env" "GitLabClientSecret" "name" .auth.gitLab.clientSecretSecretName) }}{{ end -}}
  {{/* ── Azure DevOps ── */}}
  {{- if .auth.azureDevOps.clientSecretSecretName }}{{ $e = append $e (dict "env" "AzureDevOpsClientSecret" "name" .auth.azureDevOps.clientSecretSecretName) }}{{ end -}}
  {{/* ── Microsoft / Entra ID (optional — empty = federated) ── */}}
  {{- if .auth.microsoft.clientSecretSecretName }}{{ $e = append $e (dict "env" "MicrosoftClientSecret" "name" .auth.microsoft.clientSecretSecretName) }}{{ end -}}
  {{/* ── Google ── */}}
  {{- if .auth.google.clientIdSecretName }}{{ $e = append $e (dict "env" "GoogleClientId" "name" .auth.google.clientIdSecretName) }}{{ end -}}
  {{- if .auth.google.clientSecretSecretName }}{{ $e = append $e (dict "env" "GoogleClientSecret" "name" .auth.google.clientSecretSecretName) }}{{ end -}}
  {{/* ── Azure Storage ── */}}
  {{- if .azure.storageConnectionStringSecretName }}{{ $e = append $e (dict "env" "AzureStorageConnectionString" "name" .azure.storageConnectionStringSecretName) }}{{ end -}}
  {{/* ── Proactive Messaging ── */}}
  {{- if .proactiveMessaging.apiKeySecretName }}{{ $e = append $e (dict "env" "ProactiveMessaging__ApiKey" "name" .proactiveMessaging.apiKeySecretName) }}{{ end -}}
  {{/* ── Unleash ── */}}
  {{- if .unleash.authorizationSecretName }}{{ $e = append $e (dict "env" "Unleash__Authorization" "name" .unleash.authorizationSecretName) }}{{ end -}}
{{- end -}}
{{- mustToJson $e -}}
{{- end }}

{{/*
KEDA TriggerAuthentication resource. Only rendered for AWS (IRSA pod identity).
*/}}
{{- define "saiapp.kedaTriggerAuth" -}}
{{- if or .Values.global.aws.enabled .Values.global.gcp.enabled }}
apiVersion: keda.sh/v1alpha1
kind: TriggerAuthentication
metadata:
  name: keda-trigger-auth
spec:
  podIdentity:
    {{- if .Values.global.aws.enabled }}
    provider: aws-eks
    {{- else if .Values.global.gcp.enabled }}
    provider: gcp
    {{- end }}
{{- end }}
{{- end }}

{{/*
KEDA trigger block for a ScaledJob.
Expects a dict with keys: root (top-level context $), jobType (the job's queue type).
*/}}
{{- define "saiapp.kedaTrigger" -}}
{{- $root := .root -}}
{{- $jobType := .jobType -}}
{{- if $root.Values.global.aws.enabled }}
- authenticationRef:
    name: keda-trigger-auth
  metadata:
    awsRegion: {{ $root.Values.global.aws.region }}
    queueLength: "1"
    queueURL: https://sqs.{{ $root.Values.global.aws.region }}.amazonaws.com/{{ $root.Values.global.aws.accountId }}/{{ include "saiapp.queueResourceName" (dict "prefix" $root.Values.global.queuePrefix "name" (printf "%s-events" $jobType)) }}
  type: aws-sqs-queue
{{- else if $root.Values.global.azure.enabled }}
- metadata:
    queueName: {{ include "saiapp.queueResourceName" (dict "prefix" $root.Values.global.queuePrefix "name" (printf "%s-events" $jobType)) }}
    queueLength: "1"
    cloud: AzurePublicCloud
    connectionFromEnv: AzureStorageConnectionString
  type: azure-queue
{{- else if $root.Values.global.gcp.enabled }}
- authenticationRef:
    name: keda-trigger-auth
  metadata:
    subscriptionName: {{ include "saiapp.queueResourceName" (dict "prefix" $root.Values.global.queuePrefix "name" (printf "%s-events-sub" $jobType)) }}
    mode: "SubscriptionSize"
    value: "1"
  type: gcp-pubsub
{{- end }}
{{- end }}
