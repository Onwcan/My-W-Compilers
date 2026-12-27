// Runs inside VS Code and uses a folder that "mywc init vscode" has set up, as a user would.
// tests/test-vscode.ps1 starts it twice: for a folder with single files, and for a project
// from "mywc new" (MYWC_PROJECT=1). Writes its results to the file in MYWC_RESULTS.
const vscode = require('vscode');
const fs = require('fs');
const path = require('path');

const folder = vscode.workspace.workspaceFolders[0];
const file = (name) => path.join(folder.uri.fsPath, name);
const read = (name) => (fs.existsSync(file(name)) ? fs.readFileSync(file(name), 'utf8') : '');
const sleep = (ms) => new Promise((done) => setTimeout(done, ms));
const results = [];

/** Asks again and again until there is an answer. */
async function until(what, seconds, ask) {
    for (const end = Date.now() + seconds * 1000; ;) {
        const answer = await ask();
        if (answer) return answer;
        if (Date.now() > end) throw new Error(`${what}: not after ${seconds} s`);
        await sleep(250);
    }
}

async function check(name, work) {
    const start = Date.now();
    const result = { name, pass: false, detail: '' };
    try {
        const late = sleep(240000).then(() => { throw new Error('no answer after 240 s'); });
        result.detail = String(await Promise.race([work(), late]));
        result.pass = true;
    } catch (error) {
        result.detail = String((error && error.message) || error);
    }
    result.ms = Date.now() - start;
    results.push(result);
    fs.writeFileSync(process.env.MYWC_RESULTS, JSON.stringify(results, null, 1));
}

function expect(right, detail) {
    if (!right) throw new Error(detail);
    return detail;
}

async function open(name) {
    const document = await vscode.workspace.openTextDocument(file(name));
    await vscode.window.showTextDocument(document, { preview: false });
    return document;
}

/** Starts a task with one of VS Code's own commands and waits for its end. */
async function task(command, ...args) {
    const end = new Promise((done) => {
        const listener = vscode.tasks.onDidEndTaskProcess((event) => {
            listener.dispose();
            done(event);
        });
    });
    await vscode.commands.executeCommand(command, ...args);
    const { execution, exitCode } = await end;
    return { exitCode, text: `${execution.task.name} ended with ${exitCode}` };
}
const build = () => task('workbench.action.tasks.build'); // Ctrl+Shift+B

const events = []; // what the debugger tells VS Code
let ended = 0;
const event = (name) => events.find((e) => e.event === name);

async function debug(name, options) {
    events.length = 0;
    for (const old of ['started.txt', 'result.txt', name.replace(/\.\w+$/, '.exe')]) {
        fs.rmSync(file(old), { force: true });
    }
    await open(name);
    const before = ended;
    expect(await vscode.debug.startDebugging(folder, 'mywc: debug', options), 'VS Code started the debugger');
    return { over: () => until('the end of debugging', 30, () => ended > before) };
}

const request = (name, args) => vscode.debug.activeDebugSession.customRequest(name, args);

/** Types a line for debug.cpp, which waits for it in the terminal. */
async function type(text) {
    await until('a waiting program', 60, () => read('started.txt'));
    const terminal = vscode.window.terminals.filter((t) => t.name.includes('debug.exe')).pop();
    expect(terminal, `a terminal of the program; there: ${vscode.window.terminals.map((t) => t.name)}`);
    terminal.sendText(text);
    const result = await until('the result of the program', 30, () => read('result.txt').trim());
    return expect(result === `input 1, output 1, typed ${text}`, result);
}

/** Where VS Code finds a header of an #include. */
async function header(name, include) {
    const document = await open(name);
    const at = document.positionAt(document.getText().indexOf(`<${include}>`) + 2);
    const found = await vscode.commands.executeCommand('vscode.executeDefinitionProvider', document.uri, at);
    const files = (found || []).map((f) => (f.targetUri || f.uri).fsPath);
    return files.find((f) => f.toLowerCase().startsWith(process.env.MYWC_TOOLCHAIN.toLowerCase()));
}

async function finds(name, include) {
    const settings = '.vscode/c_cpp_properties.json';
    try {
        return await until(`<${include}> in the toolchain`, 90, () => header(name, include));
    } catch (error) {
        // Says whether only the way to name the compiler is wrong.
        const gcc = path.join(process.env.MYWC_TOOLCHAIN, 'bin', 'gcc.exe');
        const own = read(settings);
        fs.writeFileSync(file(settings), own.replace('"mywc.exe"', JSON.stringify(gcc)));
        const found = await until('', 45, () => header(name, include)).catch(() => 'nothing');
        fs.writeFileSync(file(settings), own);
        throw new Error(`${error.message}; with the full path of gcc.exe: ${found}`);
    }
}

/** Opens a file and puts a breakpoint into its line that ends with `text`. */
async function breakpoint(name, text) {
    const document = await open(name);
    const line = document.getText().split('\n').findIndex((l) => l.trim().endsWith(text));
    const place = new vscode.Location(document.uri, new vscode.Position(line, 0));
    vscode.debug.addBreakpoints([new vscode.SourceBreakpoint(place)]);
    return line;
}

/** Waits until the program stops at this line and returns its thread. */
async function stopped(line) {
    const stop = await until('a stop', 60, () => event('stopped') || event('terminated'));
    expect(stop.event === 'stopped', 'it stopped, but only at its end');
    const { stackFrames: [frame] } = await request('stackTrace', { threadId: stop.body.threadId });
    const text = `${stop.body.reason}, ${frame.source && frame.source.path}:${frame.line}`;
    expect(stop.body.reason === 'breakpoint' && frame.line === line + 1, text);
    return { thread: stop.body.threadId, text };
}

async function noFalseErrors(name) {
    const document = await open(name);
    await sleep(3000);
    const errors = vscode.languages.getDiagnostics(document.uri)
        .filter((d) => d.severity === vscode.DiagnosticSeverity.Error);
    return expect(errors.length === 0, `${errors.length} errors ${errors.map((e) => `${e.source}: ${e.message}`).join('; ')}`);
}

exports.run = async () => {
    vscode.debug.onDidTerminateDebugSession(() => ended++);
    vscode.debug.registerDebugAdapterTrackerFactory('cppdbg', {
        createDebugAdapterTracker: () => ({
            onDidSendMessage: (message) => { if (message.type === 'event') events.push(message); }
        })
    });

    await check('the C/C++ extension is there', async () => {
        const extension = vscode.extensions.getExtension('ms-vscode.cpptools');
        expect(extension, 'the extension');
        await extension.activate();
        return `VS Code ${vscode.version}, C/C++ ${extension.packageJSON.version}`;
    });

    await (process.env.MYWC_PROJECT ? project() : singleFiles());
    await check('the end', async () => 'reached');
};

async function project() {
    await check('project: build', async () => {
        const { exitCode, text } = await build();
        return expect(exitCode === 0 && fs.existsSync(file('out/mywc/debug/hello.exe')), text);
    });
    await check('project: test', async () => {
        const { exitCode, text } = await task('workbench.action.tasks.runTask', 'mywc: test');
        return expect(exitCode === 0 && text.includes('mywc: test'), text);
    });
    await check('project: run', async () => {
        const { exitCode, text } = await task('workbench.action.tasks.runTask', 'mywc: run');
        return expect(exitCode === 0, text);
    });
    await check('project: F5 stops in a function of another file', async () => {
        const line = await breakpoint('src/greeting.cpp', 'name);');
        const before = ended;
        events.length = 0;
        expect(await vscode.debug.startDebugging(folder, 'mywc: debug hello'), 'VS Code started the debugger');
        const { thread, text } = await stopped(line);
        await request('continue', { threadId: thread });
        await until('the end of debugging', 30, () => ended > before);
        return text;
    });
    await check('project: IntelliSense finds its own header', async () => {
        const document = await open('src/main.cpp');
        const at = document.positionAt(document.getText().indexOf('greeting(argc') + 1);
        return until('the function', 90, async () => {
            const found = await vscode.commands.executeCommand('vscode.executeDefinitionProvider', document.uri, at);
            return (found || []).map((f) => (f.targetUri || f.uri).fsPath).find((f) => /greeting\.[ch]pp$/.test(f));
        });
    });
    await check('project: no false errors', async () => `${await noFalseErrors('src/main.cpp')}, ${await noFalseErrors('tests/greeting_test.cpp')}`);
    await check('project: a compiler error is marked in the file', async () => {
        const document = await open('src/greeting.cpp');
        fs.appendFileSync(file('src/greeting.cpp'), 'int x = nothing;\n');
        const { exitCode, text } = await build();
        expect(exitCode === 1, text);
        const mark = await until('a mark of gcc', 20,
            () => vscode.languages.getDiagnostics(document.uri).find((d) => d.source === 'gcc'));
        return expect(mark.message.includes('nothing'), `line ${mark.range.start.line + 1}: ${mark.message}`);
    });
}

async function singleFiles() {
    await check('build', async () => {
        await open('debug.cpp');
        const { exitCode, text } = await build();
        return expect(exitCode === 0 && fs.existsSync(file('debug.exe')), text);
    });
    await check('run in the terminal', async () => {
        await open('run.c');
        const { exitCode, text } = await task('workbench.action.tasks.runTask', 'mywc: run');
        return expect(exitCode === 5, text);
    });
    await check('a compiler error is marked in the file', async () => {
        const document = await open('broken.c');
        const { exitCode, text } = await build();
        expect(exitCode === 1, text);
        const mark = await until('a mark of gcc', 20,
            () => vscode.languages.getDiagnostics(document.uri).find((d) => d.source === 'gcc'));
        return expect(mark.range.start.line === 2, `line ${mark.range.start.line + 1}: ${mark.message}`);
    });

    let thread, session;
    await check('F5 builds and stops at a breakpoint', async () => {
        const line = await breakpoint('debug.cpp', '// breakpoint');
        session = await debug('debug.cpp');
        const stop = await stopped(line);
        thread = stop.thread;
        return stop.text;
    });
    await check('variables are readable', async () => {
        const { stackFrames: [frame] } = await request('stackTrace', { threadId: thread });
        const { scopes: [locals] } = await request('scopes', { frameId: frame.id });
        const { variables } = await request('variables', { variablesReference: locals.variablesReference });
        let text = '';
        for (const variable of variables) {
            text += `${variable.name}=${variable.value}`;
            if (variable.variablesReference) {
                const inside = await request('variables', { variablesReference: variable.variablesReference });
                text += ` (${inside.variables.map((v) => `${v.name}=${v.value}`).join(' ')})`;
            }
            text += '; ';
        }
        const right = [/text=[^;]*hello/, /numbers=[^;]*10[^;]*20[^;]*30/, /ages=[^;]*Ada[^;]*36/];
        return expect(right.every((r) => r.test(text)), text);
    });
    await check('typed input and output in the terminal', async () => {
        await request('continue', { threadId: thread });
        const result = await type('one two');
        await session.over();
        return result;
    });
    await check('Ctrl+F5 runs without stopping', async () => {
        session = await debug('debug.cpp', { noDebug: true });
        const result = await type('three');
        await session.over();
        return expect(!event('stopped'), result);
    });
    await check('Stop ends a running program', async () => {
        session = await debug('forever.c');
        await until('a running program', 60, () => fs.existsSync(file('started.txt')));
        await vscode.debug.stopDebugging(vscode.debug.activeDebugSession);
        await session.over();
        // Windows deletes no program that still runs.
        return until('the end of the program', 10, () => {
            try { fs.unlinkSync(file('forever.exe')); return 'it is gone'; } catch { return ''; }
        });
    });

    await check('IntelliSense: C++ headers', () => finds('debug.cpp', 'vector'));
    await check('IntelliSense: C headers', () => finds('run.c', 'stdio.h'));
    await check('IntelliSense: knows the compiler', async () => {
        const document = await open('run.c');
        const at = document.positionAt(document.getText().indexOf('__GNUC__') + 1);
        return until('the value of __GNUC__', 30, async () => {
            const hovers = await vscode.commands.executeCommand('vscode.executeHoverProvider', document.uri, at);
            const text = (hovers || []).flatMap((h) => h.contents).map((c) => c.value || c).join(' ');
            return /__GNUC__ 16\b/.test(text) && text;
        });
    });
    await check('IntelliSense: no false errors', () => noFalseErrors('debug.cpp'));
}
