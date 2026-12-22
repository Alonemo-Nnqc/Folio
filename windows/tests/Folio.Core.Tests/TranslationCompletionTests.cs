using Folio.Core.Translate;

namespace Folio.Core.Tests;

public class TranslationCompletionTests
{
    [Fact]
    public void BatchesWaitAndSelectFirstSavedInRequestOrder()
    {
        var batch = new TranslationCompletion(isBatch: true);
        var first = new TranslationCompletion.Result("first", "first-translation");
        var second = new TranslationCompletion.Result("second", "second-translation");
        batch.Admit("first");
        batch.Admit("cancelled");
        batch.Admit("second");

        Assert.Null(batch.Finish("rejected"));
        Assert.Null(batch.Finish("second", second));
        Assert.Null(batch.Finish("cancelled"));
        Assert.Equal(new TranslationCompletion.Summary(first, 2, 3, true), batch.Finish("first", first));
        Assert.Null(batch.Finish("first", first));
    }

    [Fact]
    public void RequestsWithNoSavedOutputDoNotNotify()
    {
        var batch = new TranslationCompletion(isBatch: true);
        batch.Admit("failed");
        batch.Admit("cancelled");

        Assert.Null(batch.Finish("failed"));
        Assert.Null(batch.Finish("cancelled"));
    }

    [Fact]
    public void IndependentSingleRequestsAreNotGrouped()
    {
        var result = new TranslationCompletion.Result("paper", "translation");
        var request = new TranslationCompletion(isBatch: false);
        var retry = new TranslationCompletion(isBatch: false);
        request.Admit("paper");
        retry.Admit("paper");

        Assert.Null(request.Finish("paper"));
        Assert.Equal(new TranslationCompletion.Summary(result, 1, 1, false), retry.Finish("paper", result));
    }
}
