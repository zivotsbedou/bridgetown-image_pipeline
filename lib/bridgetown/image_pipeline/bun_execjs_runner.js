(async function(program) {
  function result(status, value, stack) {
    return JSON.stringify(stack ? [status, value, stack] : [status, value]);
  }

  try {
    const value = await program.call(
      {},
      globalThis,
      globalThis,
      process,
      module,
      exports,
      require,
      console,
      setTimeout,
      setInterval,
      clearTimeout,
      clearInterval,
      setImmediate,
      clearImmediate
    );
    await Bun.write(Bun.stdout, typeof value === "undefined" ? result("ok") : result("ok", value));
    process.exit(0);
  } catch (error) {
    await Bun.write(Bun.stdout, result("err", String(error), error.stack));
    process.exit(0);
  }
})(async function(
  self, global, process, module, exports, require, console,
  setTimeout, setInterval, clearTimeout, clearInterval, setImmediate, clearImmediate
) {
  #{source}
});
