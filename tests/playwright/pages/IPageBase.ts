// ABOUTME: Base interface for all page objects in the test suite
// ABOUTME: Defines common navigation contract for page object pattern

export interface IPageBase {
  navigateToBaseAsync(): Promise<void>;
}
