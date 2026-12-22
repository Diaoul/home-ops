---
name: adding-a-secret
description: >
  Give an app a Secret in home-ops without ever seeing its values. Use when an app needs a new
  Secret, a new key in an existing one, or a CNPG database password.
---

# Adding a secret

Values live in the Bitwarden Secrets Manager project `Home Ops`; External Secrets copies them into
the cluster. Nothing secret is committed, not even encrypted. Agents write the `ExternalSecret`;
only the user has a token that can write to Bitwarden.

1. Add `app/externalsecret.yaml`, named after the app, and list it in `app/kustomization.yaml`:

   ```yaml
   ---
   # yaml-language-server: $schema=https://k8s-schemas.home-operations.com/external-secrets.io/externalsecret_v1.json
   apiVersion: external-secrets.io/v1
   kind: ExternalSecret
   metadata:
     name: <app>
   spec:
     secretStoreRef:
       kind: ClusterSecretStore
       name: bitwarden
     dataFrom:
       - extract:
           key: <app>
   ```

2. Add `external-secrets-stores` (namespace `external-secrets`) to `dependsOn` in the app's `ks.yaml`.
3. Ask the user to create the Bitwarden secret **before the merge**: named `<app>`, its value a YAML
   map of the keys, every value in single quotes. Give them the map with the values left empty,
   and `openssl rand -hex 32` for each one that is only random.

   ```yaml
   APP_SECRET_KEY: ""
   ```

The Bitwarden name is unique in the project: if two namespaces need a Secret of the same name,
prefix it with the namespace. Never use `dataFrom.find`: it returns every secret the store can see.

A changed value reaches the cluster within an hour, and Reloader restarts the app.

## A value shared by two secrets

Store it once and extract it from both `ExternalSecret`s. With a template, the Secret holds only
the keys the template lists:

```yaml
spec:
  target:
    template:
      data:
        APP_SECRET_KEY: "{{ .APP_SECRET_KEY }}"
        DATABASE_URL: postgresql://<app>:{{ .password }}@postgres-rw.database.svc.cluster.local/<app>
  dataFrom:
    - extract:
        key: <app>
    - extract:
        key: <app>-db
```

Never use `remoteRef.property`: the Bitwarden provider ignores it and returns the whole secret.
