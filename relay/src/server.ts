#!/usr/bin/env node
/**
 * Relay CLI entry point.
 *
 *   node dist/server.js --port=31234 --bind=0.0.0.0
 */

import { type RelayOptions, RelayServer } from './relay.js';

function parseArgs(argv: readonly string[]): RelayOptions {
    const options: RelayOptions = {};
    for (const arg of argv) {
        if (arg.startsWith('--port=')) {
            const rawPort = arg.slice('--port='.length);
            if (!/^\d+$/.test(rawPort)) {
                throw new Error(`invalid --port: ${arg}`);
            }
            const port = Number.parseInt(rawPort, 10);
            if (port < 0 || port > 65_535) {
                throw new Error(`invalid --port: ${arg}`);
            }
            options.port = port;
        } else if (arg.startsWith('--bind=')) {
            options.bind = arg.slice('--bind='.length);
        } else if (arg.startsWith('--parent-pid=')) {
            const rawPid = arg.slice('--parent-pid='.length);
            if (!/^\d+$/.test(rawPid)) {
                throw new Error(`invalid --parent-pid: ${arg}`);
            }
            const pid = Number.parseInt(rawPid, 10);
            if (pid <= 0) {
                throw new Error(`invalid --parent-pid: ${arg}`);
            }
            options.parentPid = pid;
        } else if (arg.startsWith('--')) {
            throw new Error(`unknown option: ${arg}`);
        }
    }
    return options;
}

function processExists(pid: number): boolean {
    try {
        process.kill(pid, 0);
        return true;
    } catch (error) {
        return (error as NodeJS.ErrnoException).code === 'EPERM';
    }
}

async function main(): Promise<void> {
    let options: RelayOptions;
    try {
        options = parseArgs(process.argv.slice(2));
    } catch (error) {
        console.error('RELAY_ERROR', JSON.stringify({ error: (error as Error).message }));
        process.exit(2);
        return;
    }
    const server = new RelayServer(options);
    try {
        await server.start();
    } catch {
        process.exit(1);
    }
    const shutdown = (): void => {
        console.log('RELAY_STOPPED', JSON.stringify({ port: server.port }));
        server.stop();
        process.exit(0);
    };
    process.on('SIGINT', shutdown);
    process.on('SIGTERM', shutdown);
    // A headless bot can be killed with SIGKILL, so its _exit_tree cleanup never
    // runs. Do not leave an orphaned relay holding the port: the relay watches
    // the owner process id and exits as soon as the Godot owner disappears.
    const parentPid = options.parentPid;
    if (parentPid !== undefined) {
        const parentWatch = setInterval(() => {
            if (!processExists(parentPid)) {
                console.log('RELAY_PARENT_GONE', JSON.stringify({ parentPid, port: server.port }));
                shutdown();
            }
        }, 1_000);
        parentWatch.unref();
    }
}

main().catch((error: unknown) => {
    console.error('RELAY_FATAL', error);
    process.exit(1);
});
