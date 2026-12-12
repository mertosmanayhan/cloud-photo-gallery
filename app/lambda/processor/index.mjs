// Event-driven function: triggered by S3 "ObjectCreated" on uploads/.
// 1) validates the file, 2) stores metadata in DynamoDB,
// 3) writes an audit row to Azure Table Storage (cross-cloud call) using an
//    Entra service principal. Its client secret comes from AWS Secrets Manager.
import { S3Client, HeadObjectCommand, DeleteObjectCommand } from "@aws-sdk/client-s3";
import { DynamoDBClient } from "@aws-sdk/client-dynamodb";
import { DynamoDBDocumentClient, PutCommand } from "@aws-sdk/lib-dynamodb";
import { SecretsManagerClient, GetSecretValueCommand } from "@aws-sdk/client-secrets-manager";

const s3 = new S3Client({});
const ddb = DynamoDBDocumentClient.from(new DynamoDBClient({}));
const sm = new SecretsManagerClient({});
const { TABLE_NAME, SECRET_ID, AZURE_TENANT_ID, AZURE_CLIENT_ID, TABLE_ENDPOINT } = process.env;

const MAX_BYTES = 5 * 1024 * 1024;
let cachedSecret;
let cachedToken; // { value, expiresAt }

async function getClientSecret() {
  if (!cachedSecret) {
    const res = await sm.send(new GetSecretValueCommand({ SecretId: SECRET_ID }));
    cachedSecret = res.SecretString;
  }
  return cachedSecret;
}

async function getAzureToken() {
  if (cachedToken && cachedToken.expiresAt > Date.now() + 60_000) return cachedToken.value;
  const res = await fetch(`https://login.microsoftonline.com/${AZURE_TENANT_ID}/oauth2/v2.0/token`, {
    method: "POST",
    headers: { "content-type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({
      grant_type: "client_credentials",
      client_id: AZURE_CLIENT_ID,
      client_secret: await getClientSecret(),
      scope: "https://storage.azure.com/.default",
    }),
    signal: AbortSignal.timeout(10000),
  });
  if (!res.ok) throw new Error(`Entra token request failed (${res.status})`);
  const body = await res.json();
  cachedToken = { value: body.access_token, expiresAt: Date.now() + body.expires_in * 1000 };
  return cachedToken.value;
}

async function notifyAzure({ userId, photoId, filename, size }) {
  try {
    const res = await fetch(`${TABLE_ENDPOINT}photoevents`, {
      method: "POST",
      headers: {
        Authorization: `Bearer ${await getAzureToken()}`,
        "x-ms-version": "2023-11-03",
        "x-ms-date": new Date().toUTCString(),
        Accept: "application/json;odata=nometadata",
        "Content-Type": "application/json",
        Prefer: "return-no-content",
      },
      body: JSON.stringify({
        PartitionKey: userId,
        RowKey: `${Date.now()}-${photoId}`,
        photoId,
        filename,
        size,
        source: "aws-lambda",
        receivedAt: new Date().toISOString(),
      }),
      signal: AbortSignal.timeout(10000),
    });
    console.log("azure table write", res.status);
  } catch (err) {
    // The upload itself must not fail because the audit write failed.
    console.error("azure table write failed", err);
  }
}

export const handler = async (event) => {
  for (const record of event.Records ?? []) {
    const bucket = record.s3.bucket.name;
    const key = decodeURIComponent(record.s3.object.key.replace(/\+/g, " "));
    // key layout: uploads/{userId}/{photoId}/{filename}
    const [, userId, photoId, ...rest] = key.split("/");
    const filename = rest.join("/");
    if (!userId || !photoId || !filename) {
      console.warn("unexpected key", key);
      continue;
    }

    const head = await s3.send(new HeadObjectCommand({ Bucket: bucket, Key: key }));
    if (head.ContentLength > MAX_BYTES) {
      console.warn("file too large, deleting", key, head.ContentLength);
      await s3.send(new DeleteObjectCommand({ Bucket: bucket, Key: key }));
      continue;
    }

    const item = {
      userId,
      photoId,
      key,
      filename,
      size: head.ContentLength,
      contentType: head.ContentType,
      createdAt: new Date().toISOString(),
    };
    await ddb.send(new PutCommand({ TableName: TABLE_NAME, Item: item }));
    console.log("stored", photoId);

    await notifyAzure({ userId, photoId, filename, size: item.size });
  }
};
