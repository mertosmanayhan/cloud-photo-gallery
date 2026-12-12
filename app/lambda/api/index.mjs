import { DynamoDBClient } from "@aws-sdk/client-dynamodb";
import {
  DynamoDBDocumentClient,
  QueryCommand,
  DeleteCommand,
} from "@aws-sdk/lib-dynamodb";
import { S3Client, PutObjectCommand, GetObjectCommand, DeleteObjectCommand } from "@aws-sdk/client-s3";
import { getSignedUrl } from "@aws-sdk/s3-request-presigner";
import { randomUUID } from "node:crypto";

const ddb = DynamoDBDocumentClient.from(new DynamoDBClient({}));
const s3 = new S3Client({});
const { TABLE_NAME, BUCKET_NAME } = process.env;

const ALLOWED_TYPES = new Set(["image/jpeg", "image/png", "image/webp", "image/gif"]);

const json = (statusCode, body) => ({
  statusCode,
  headers: { "content-type": "application/json" },
  body: JSON.stringify(body),
});

const safeName = (name) =>
  String(name || "photo").replace(/[^a-zA-Z0-9._-]/g, "_").slice(-80) || "photo";

export const handler = async (event) => {
  // API Gateway already validated the Entra ID token; the claims are trusted here.
  const claims = event.requestContext?.authorizer?.jwt?.claims ?? {};
  const userId = claims.oid ?? claims.sub;
  if (!userId) return json(401, { error: "unauthorized" });

  try {
    switch (event.routeKey) {
      case "GET /photos": {
        const res = await ddb.send(
          new QueryCommand({
            TableName: TABLE_NAME,
            KeyConditionExpression: "userId = :u",
            ExpressionAttributeValues: { ":u": userId },
          }),
        );
        const items = await Promise.all(
          (res.Items ?? []).map(async (item) => ({
            photoId: item.photoId,
            filename: item.filename,
            size: item.size,
            createdAt: item.createdAt,
            url: await getSignedUrl(s3, new GetObjectCommand({ Bucket: BUCKET_NAME, Key: item.key }), {
              expiresIn: 300,
            }),
          })),
        );
        items.sort((a, b) => (a.createdAt < b.createdAt ? 1 : -1));
        return json(200, { photos: items });
      }

      case "POST /photos/upload-url": {
        const body = JSON.parse(event.body || "{}");
        if (!ALLOWED_TYPES.has(body.contentType)) {
          return json(400, { error: "Only JPEG, PNG, WebP and GIF images are allowed." });
        }
        const photoId = randomUUID();
        const key = `uploads/${userId}/${photoId}/${safeName(body.filename)}`;
        const uploadUrl = await getSignedUrl(
          s3,
          new PutObjectCommand({ Bucket: BUCKET_NAME, Key: key, ContentType: body.contentType }),
          { expiresIn: 120 },
        );
        return json(200, { uploadUrl, photoId, key });
      }

      case "DELETE /photos/{photoId}": {
        const photoId = event.pathParameters?.photoId;
        const res = await ddb.send(
          new DeleteCommand({
            TableName: TABLE_NAME,
            Key: { userId, photoId },
            ReturnValues: "ALL_OLD",
          }),
        );
        if (!res.Attributes) return json(404, { error: "not found" });
        await s3.send(new DeleteObjectCommand({ Bucket: BUCKET_NAME, Key: res.Attributes.key }));
        return json(200, { deleted: photoId });
      }

      default:
        return json(404, { error: "route not found" });
    }
  } catch (err) {
    console.error("api error", err);
    return json(500, { error: "internal error" });
  }
};
