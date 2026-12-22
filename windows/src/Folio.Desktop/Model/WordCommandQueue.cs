using Folio.Core.Word;

namespace Folio.App;

/// <summary>
/// Commands queued for the Word add-in. The add-in picks them up with a long poll and reports each result back;
/// callers wait for that result (the picker submit, a quick citation) with a timeout of their own.
/// </summary>
public sealed class WordCommandQueue
{
    readonly object _lock = new();
    readonly LinkedList<WordCommand> _pending = new();
    readonly List<TaskCompletionSource<WordCommand?>> _waiters = [];
    readonly Dictionary<string, TaskCompletionSource<WordCommandResult>> _results = new(StringComparer.Ordinal);

    public Task<WordCommandResult> Enqueue(WordCommand command)
    {
        var result = new TaskCompletionSource<WordCommandResult>(TaskCreationOptions.RunContinuationsAsynchronously);
        TaskCompletionSource<WordCommand?>? waiter = null;
        lock (_lock)
        {
            _results[command.Id] = result;
            if (_waiters.Count > 0)
            {
                waiter = _waiters[0];
                _waiters.RemoveAt(0);
            }
            else
            {
                _pending.AddLast(command);
            }
        }
        waiter?.TrySetResult(command);
        return result.Task;
    }

    public void Complete(WordCommandResult result)
    {
        TaskCompletionSource<WordCommandResult>? waiting;
        lock (_lock)
        {
            if (!_results.Remove(result.Id, out waiting)) return;
            for (var node = _pending.First; node != null;)
            {
                var next = node.Next;
                if (node.Value.Id == result.Id) _pending.Remove(node);
                node = next;
            }
        }
        waiting.TrySetResult(result);
    }

    /// <summary>Gives up on a command whose result never arrived; a late result is ignored.</summary>
    public void Abandon(string commandId, string error)
    {
        TaskCompletionSource<WordCommandResult>? waiting;
        lock (_lock)
        {
            if (!_results.Remove(commandId, out waiting)) return;
            for (var node = _pending.First; node != null;)
            {
                var next = node.Next;
                if (node.Value.Id == commandId) _pending.Remove(node);
                node = next;
            }
        }
        waiting.TrySetResult(new WordCommandResult { Id = commandId, Ok = false, Error = error });
    }

    /// <summary>The next command for the add-in, or null when none arrived within <paramref name="wait"/>.</summary>
    public async Task<WordCommand?> NextAsync(TimeSpan wait, CancellationToken ct)
    {
        TaskCompletionSource<WordCommand?> waiter;
        lock (_lock)
        {
            if (_pending.Count > 0)
            {
                var command = _pending.First!.Value;
                _pending.RemoveFirst();
                return command;
            }
            waiter = new TaskCompletionSource<WordCommand?>(TaskCreationOptions.RunContinuationsAsynchronously);
            _waiters.Add(waiter);
        }
        using var linked = CancellationTokenSource.CreateLinkedTokenSource(ct);
        linked.CancelAfter(wait);
        using var registration = linked.Token.Register(() =>
        {
            lock (_lock) _waiters.Remove(waiter);
            waiter.TrySetResult(null);
        });
        return await waiter.Task.ConfigureAwait(false);
    }

    /// <summary>The bridge stopped (Folio quitting, or Word integration switched off).</summary>
    public void FailAll(string error)
    {
        List<TaskCompletionSource<WordCommandResult>> waiting;
        lock (_lock)
        {
            waiting = [.. _results.Values];
            _results.Clear();
            _pending.Clear();
            foreach (var waiter in _waiters) waiter.TrySetResult(null);
            _waiters.Clear();
        }
        foreach (var result in waiting) result.TrySetResult(new WordCommandResult { Ok = false, Error = error });
    }
}
