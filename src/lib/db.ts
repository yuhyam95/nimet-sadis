
import { MongoClient, Db, ServerApiVersion } from 'mongodb';
import type { UserDocument } from '@/types';
import bcrypt from 'bcryptjs';

const DB_NAME = process.env.DB_NAME || 'nimet_sadis_db'; // You can set a default DB name or use an env var

let cachedClient: MongoClient | null = null;
let cachedDb: Db | null = null;

async function setupInitialUser(db: Db) {
    const initialPassword = process.env.INITIAL_ADMIN_PASSWORD;
    if (!initialPassword) {
        return;
    }

    const usersCollection = db.collection<UserDocument>('users');
    const userCount = await usersCollection.countDocuments();

    if (userCount === 0) {
        console.log("No users found. Creating default admin user...");
        const hashedPassword = await bcrypt.hash(initialPassword, 12);

        const defaultAdmin: UserDocument = {
            username: 'admin',
            email: 'admin@nimet.gov.ng',
            hashedPassword: hashedPassword,
            roles: ['admin'],
            station: 'Headquarters',
            createdAt: new Date(),
            status: 'active',
        };

        await usersCollection.insertOne(defaultAdmin);
        console.log("==========================================");
        console.log("Default admin user created successfully.");
        console.log(`Username: ${defaultAdmin.username}`);
        console.log("The one-time INITIAL_ADMIN_PASSWORD should now be removed from the environment.");
        console.log("==========================================");
    }
}


export async function connectToDatabase(): Promise<{ client: MongoClient, db: Db }> {
  if (cachedClient && cachedDb) {
    try {
      // Ping the database to check if connection is still alive
      await cachedClient.db('admin').command({ ping: 1 });
      return { client: cachedClient, db: cachedDb };
    } catch (e) {
      // Connection might have been lost, clear cache and reconnect
      cachedClient = null;
      cachedDb = null;
    }
  }

  const mongodbUri = process.env.MONGODB_URI;
  if (!mongodbUri) {
    throw new Error('MONGODB_URI is not configured');
  }

  const client = new MongoClient(mongodbUri, {
    serverApi: {
      version: ServerApiVersion.v1,
      strict: true,
      deprecationErrors: true,
    }
  });

  try {
    await client.connect();
    const db = client.db(DB_NAME);
    cachedClient = client;
    cachedDb = db;
    console.log("Successfully connected to MongoDB and database: " + DB_NAME);

    // Run initial setup to ensure a default user exists
    await setupInitialUser(db);

    return { client, db };
  } catch (e) {
    console.error("Failed to connect to MongoDB", e);
    throw e; // Rethrow error after logging
  }
}
