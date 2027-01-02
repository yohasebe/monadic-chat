// The start window's two areas and the divider between them (index.html).
// Disable Cmd/Ctrl+A in the main window
document.addEventListener('keydown', function(event) {
  // Check if Cmd (macOS) or Ctrl (Windows/Linux) is pressed with A
  if ((event.metaKey || event.ctrlKey) && event.key === 'a') {
    // Prevent the default select all behavior
    event.preventDefault();
    event.stopPropagation();
    console.log('Cmd/Ctrl+A was disabled in the main window');
  }
}, true);

const messageWrapper = document.querySelector('.message-wrapper');
const messages = document.getElementById('messages');
const output = document.getElementById('output');
const divider = document.getElementById('divider');
let isDragging = false;

// Function to set initial heights based on a ratio
function setInitialHeights(ratio) {
  const wrapperHeight = messageWrapper.clientHeight - divider.offsetHeight;
  const messagesHeight = wrapperHeight * ratio;
  const outputHeight = wrapperHeight - messagesHeight;
  messages.style.height = `${messagesHeight}px`;
  output.style.height = `${outputHeight}px`;
}

// Set the initial ratio
setInitialHeights(0.75); // Adjust this value to your preferred starting ratio

// Add the draggable functionality
divider.addEventListener('mousedown', function(e) {
  isDragging = true;
  e.preventDefault(); // Prevent text selection during drag
});

document.addEventListener('mousemove', function(e) {
  if (!isDragging) return;
  const totalHeight = messageWrapper.clientHeight - divider.offsetHeight;
  const messagesHeight = e.clientY - messageWrapper.offsetTop - divider.offsetHeight / 2;
  const outputHeight = totalHeight - messagesHeight;
  messages.style.height = `${messagesHeight}px`;
  output.style.height = `${outputHeight}px`;
});

document.addEventListener('mouseup', function(e) {
  isDragging = false;
});

// Adjust the heights on window resize
window.addEventListener('resize', function() {
  const currentRatio = messages.offsetHeight / (messages.offsetHeight + output.offsetHeight);
  setInitialHeights(currentRatio);
});
